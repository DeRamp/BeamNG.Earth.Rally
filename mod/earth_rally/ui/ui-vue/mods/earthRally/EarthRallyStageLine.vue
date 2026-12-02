<template>
  <!-- A stage's own line, drawn (docs/mockups-ui-revamp/plan.html): the route seen from above at 30 degrees, each
       point raised by its height with a faint wall down to the ground ("iso": the stage list's rows and the stage
       page), or its height along the stage with the surface under it ("profile": the stage page only). One drawing
       from menu.lua's shape ({ lengthM, x, y, z }: metres east and north of the start, heights in metres; z absent
       when the line has none) and surface ({ parts = { { kind, from, to } } }). Nothing to draw: nothing drawn. -->
  <svg v-if="ok" class="er-sl" :width="width" :height="height" :viewBox="`0 0 ${width} ${height}`">
    <template v-if="mode === 'iso'">
      <path :d="iso.ground" class="er-sl-ground" :stroke-width="thin ? 2 : 4" />
      <path v-for="(w, i) in iso.walls" :key="'w' + i" :d="w" class="er-sl-wall" />
      <line v-for="(s, i) in iso.segs" :key="'s' + i" :x1="s[0]" :y1="s[1]" :x2="s[2]" :y2="s[3]"
        :stroke="kindColour(s[4])" :stroke-width="thin ? 2.5 : 5" stroke-linecap="round" />
      <template v-if="!thin">
        <g v-for="(m, i) in iso.splits" :key="'m' + i">
          <circle :cx="m[0]" :cy="m[1]" r="9" class="er-sl-mark" />
          <text :x="m[0]" :y="m[1] + 4" class="er-sl-marknum">{{ i + 1 }}</text>
        </g>
      </template>
      <circle :cx="iso.start[0]" :cy="iso.start[1]" :r="thin ? 4 : 7" class="er-sl-start" />
      <rect :x="iso.finish[0] - (thin ? 4 : 6)" :y="iso.finish[1] - (thin ? 4 : 6)" :width="thin ? 8 : 12"
        :height="thin ? 8 : 12" class="er-sl-finish" />
    </template>
    <template v-else>
      <template v-if="prof">
        <path :d="prof.area" class="er-sl-area" />
        <path :d="prof.line" class="er-sl-line" />
        <g v-for="(t, i) in SPLITS" :key="'t' + i">
          <line :x1="t * prof.w" :x2="t * prof.w" :y1="prof.top" :y2="prof.base" class="er-sl-split" />
          <text :x="t * prof.w" :y="prof.top - 8" class="er-sl-label" text-anchor="middle">Split {{ i + 1 }}</text>
        </g>
        <text :x="prof.w" y="14" class="er-sl-label" text-anchor="end">{{ prof.range }}</text>
      </template>
      <rect v-for="(p, i) in strip" :key="'p' + i" :x="p.x" :y="stripY" :width="p.w" height="8" :fill="kindColour(p.kind)" />
      <text v-for="(t, i) in ticks" :key="'k' + i" :x="t.x" :y="stripY + 28" class="er-sl-label" :text-anchor="t.anchor">{{ t.label }}</text>
    </template>
  </svg>
</template>

<script setup>
import { computed } from "vue"
import { units, MILE_M } from "./store.js"

const props = defineProps({
  shape: { type: Object, default: null },
  surface: { type: Object, default: null },
  mode: { type: String, default: "iso" },        // 'iso' | 'profile'
  width: { type: Number, default: 240 },
  height: { type: Number, default: 80 },
  thin: { type: Boolean, default: false },       // the stage list's thumbnail: thinner strokes, no split marks
  zSpan: { type: Number, default: 0 },           // height range (m) drawn at full height: the list passes the rally's
                                                 // largest, so its thumbnails share one scale; 0 = this stage's own
})

const SPLITS = [0.25, 0.5, 0.75]
const KIND = { tarmac: "var(--er-tarmac)", gravel: "var(--er-gravel)", dirt: "var(--er-dirt)", snow: "var(--er-snow)" }
// (a line with no surface known draws in ink, not in a made-up colour)
const kindColour = k => KIND[k] || "var(--er-ink-2)"

const n = computed(() => (props.shape && Array.isArray(props.shape.x) ? props.shape.x.length : 0))
const ok = computed(() => n.value >= 2 && (props.mode === "iso" || props.shape.lengthM > 0))

// the surface kind at a fraction of the stage
function kindAt(f) {
  const parts = (props.surface && props.surface.parts) || []
  for (const p of parts) if (f >= p.from && f <= p.to) return p.kind
  return null
}

const iso = computed(() => {
  const s = props.shape, N = n.value
  const xs = s.x, ys = s.y, zs = Array.isArray(s.z) ? s.z : null
  let x0 = Infinity, x1 = -Infinity, y0 = Infinity, y1 = -Infinity, z0 = Infinity, z1 = -Infinity
  for (let i = 0; i < N; i++) {
    x0 = Math.min(x0, xs[i]); x1 = Math.max(x1, xs[i]); y0 = Math.min(y0, ys[i]); y1 = Math.max(y1, ys[i])
    if (zs) { z0 = Math.min(z0, zs[i]); z1 = Math.max(z1, zs[i]) }
  }
  const span = Math.max(x1 - x0, y1 - y0, 1), cx = (x0 + x1) / 2, cy = (y0 + y1) / 2
  const C = Math.cos(Math.PI / 6), S = Math.sin(Math.PI / 6)
  // height drawn at a fixed share of the drawing, so a gentle stage still reads as one (exaggerated, as rally
  // games' stage maps are); none without heights
  const HZ = props.thin ? 0.38 : 0.3
  const zr = zs && z1 > z0 ? z1 - z0 : 0
  const zScale = Math.max(zr, props.zSpan || 0)
  // (the owner, 2026-12-02: "all stage diagrams ... need to run from left to right") the plan turned so the start
  // is on the left and the finish on the right: the start-to-finish line laid along the screen's x once projected
  // (that is the plan's (1, -1) here: x on screen is (u - v) * C). North no longer up; a loop (start at the finish)
  // stays as it is.
  // (y flipped first, as north up the screen had it, so the turn is only a turn: never a mirror image)
  const dx = xs[N - 1] - xs[0], dy = -(ys[N - 1] - ys[0])
  const th = Math.hypot(dx, dy) > span * 0.05 ? -Math.PI / 4 - Math.atan2(dy, dx) : 0
  const cr = Math.cos(th), sr = Math.sin(th)
  const pr = (i, up) => {
    const a = (xs[i] - cx) / span, b = -(ys[i] - cy) / span
    const u = a * cr - b * sr, v = a * sr + b * cr
    const h = up && zr ? ((zs[i] - z0) / zScale) * HZ : 0
    return [(u - v) * C, (u + v) * S - h, u + v]
  }
  const G = [], E = []
  for (let i = 0; i < N; i++) { G.push(pr(i, false)); E.push(pr(i, true)) }
  let bx0 = Infinity, bx1 = -Infinity, by0 = Infinity, by1 = -Infinity
  for (const p of G.concat(E)) { bx0 = Math.min(bx0, p[0]); bx1 = Math.max(bx1, p[0]); by0 = Math.min(by0, p[1]); by1 = Math.max(by1, p[1]) }
  const pad = props.thin ? 5 : 14
  const k = Math.min((props.width - 2 * pad) / Math.max(bx1 - bx0, 1e-6), (props.height - 2 * pad) / Math.max(by1 - by0, 1e-6))
  const ox = (props.width - (bx1 - bx0) * k) / 2 - bx0 * k, oy = (props.height - (by1 - by0) * k) / 2 - by0 * k
  const T = p => [+(ox + p[0] * k).toFixed(1), +(oy + p[1] * k).toFixed(1)]
  const g = G.map(T), e = E.map(T)
  // walls drawn back to front (the far side first), so a near one covers a far one
  const order = []
  for (let i = 0; i < N - 1; i++) order.push(i)
  order.sort((a, b) => (G[a][2] + G[a + 1][2]) - (G[b][2] + G[b + 1][2]))
  const walls = zr ? order.map(i => `M${g[i][0]} ${g[i][1]}L${g[i + 1][0]} ${g[i + 1][1]}L${e[i + 1][0]} ${e[i + 1][1]}L${e[i][0]} ${e[i][1]}Z`) : []
  const segs = []
  for (let i = 0; i < N - 1; i++) segs.push([e[i][0], e[i][1], e[i + 1][0], e[i + 1][1], kindAt((i + 0.5) / (N - 1))])
  return {
    ground: g.map((p, i) => (i ? "L" : "M") + p[0] + " " + p[1]).join(""),
    walls, segs,
    splits: SPLITS.map(t => e[Math.round(t * (N - 1))]),
    start: e[0], finish: e[N - 1],
  }
})

const STRIP_H = 40          // under the profile: the surface strip (8) and the distance labels
const stripY = computed(() => props.height - STRIP_H)

const prof = computed(() => {
  const z = props.shape && Array.isArray(props.shape.z) ? props.shape.z : null
  if (!z) return null
  const N = z.length, w = props.width, top = 34, base = stripY.value - 6
  const mn = Math.min(...z), mx = Math.max(...z), r = mx - mn || 1
  let d = ""
  for (let i = 0; i < N; i++) d += (i ? "L" : "M") + ((i / (N - 1)) * w).toFixed(1) + " " + (top + (1 - (z[i] - mn) / r) * (base - top)).toFixed(1)
  const ft = units() === "mi"
  const h = m => Math.round(ft ? m * 3.28084 : m).toLocaleString("en-US") + (ft ? " ft" : " m")
  return { line: d, area: d + `L${w} ${base}L0 ${base}Z`, w, top, base, range: `${h(mn)} to ${h(mx)}` }
})

const strip = computed(() => {
  const parts = (props.surface && props.surface.parts) || []
  if (!parts.length) return [{ x: 0, w: props.width, kind: null }]
  return parts.map(p => ({ x: p.from * props.width, w: Math.max(1, (p.to - p.from) * props.width), kind: p.kind }))
})

// distance labels along the profile: whole miles or km, and the stage's length at the end
const ticks = computed(() => {
  const L = props.shape ? props.shape.lengthM : 0
  if (!(L > 0)) return []
  const unit = units() === "mi" ? MILE_M : 1000, total = L / unit
  const step = total > 16 ? 4 : total > 8 ? 2 : total > 3 ? 1 : 0.5
  const out = [{ x: 0, label: "0", anchor: "start" }]
  for (let v = step; v < total - step * 0.6; v += step) out.push({ x: (v / total) * props.width, label: String(v), anchor: "middle" })
  out.push({ x: props.width, label: `${total.toFixed(1)} ${units()}`, anchor: "end" })
  return out
})
</script>

<style lang="scss" scoped>
.er-sl { display: block; overflow: visible; }
.er-sl-ground { fill: none; stroke: rgba(0, 0, 0, 0.55); stroke-linejoin: round; }
.er-sl-wall { fill: rgba(244, 241, 234, 0.1); stroke: rgba(244, 241, 234, 0.1); stroke-width: 0.6; }
.er-sl-mark { fill: var(--er-panel); stroke: var(--er-ink); stroke-width: 2; }
.er-sl-marknum { fill: var(--er-ink); font-size: 12px; font-weight: 700; text-anchor: middle; }
.er-sl-start { fill: var(--er-faster); }
.er-sl-finish { fill: var(--er-ink); }
.er-sl-area { fill: rgba(244, 241, 234, 0.08); }
.er-sl-line { fill: none; stroke: var(--er-ink); stroke-width: 2.5; stroke-linejoin: round; }
.er-sl-split { stroke: rgba(244, 241, 234, 0.2); stroke-dasharray: 3 4; }
.er-sl-label { fill: var(--er-dim); font-size: 14px; }
</style>
