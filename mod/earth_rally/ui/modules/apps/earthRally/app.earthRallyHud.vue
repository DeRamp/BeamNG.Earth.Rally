<template>
  <!-- Earth Rally's HUD (docs/mockups-1.2.0/hud.html): one full-screen, click-through app in the stage layout
       (settings/ui_apps/.../earthRallyStage), drawing what the stream 'earthRally' says is up (Lua:
       earthRally/hudFrame.lua, its `show` table). Placed by hand at the mock-up's places for 1920x1080. The game's
       own rally apps (countdown, stage time, progress bar) sit beside it in the same layout. -->
  <div class="er-hud" v-if="f">

    <!-- 1 driving to the stage: the stock dashboard's look, in the countdown's place -->
    <div v-if="show.next" class="er-panel er-next">
      <div class="er-next-main">
      <div class="er-next-clock">
        <div class="er-label">Rally clock</div>
        <div class="er-pink">{{ f.clockText }}</div>
      </div>
      <div class="er-next-what">
        <span class="er-muted">Next</span> {{ fmt.ssName(stage) }}
        <span class="er-sub">· {{ fmt.len(stage.lengthM, units) }}</span>
      </div>
      <div class="er-next-to" v-if="f.control === 'atc'">
        <span class="er-badge er-tc">ATC</span>
        <span class="er-big-dist">{{ fmt.dist(f.toControlM, units) }}</span>
        <span class="er-next-text">Stop at the time control (red clock board).<br>You get your start time there.</span>
      </div>
      <div class="er-next-to" v-else>
        <span class="er-next-text">Getting ready: the world loading at the stage{{ f.preview ? " (preview)" : "" }}...</span>
      </div>
      </div>
      <!-- where you are, and what BeamNG.Earth has to say: rows of this panel, not boxes of its own -->
      <div v-if="show.where === 'next'" class="er-where">
        <span class="er-where-pin"></span>
        <span v-if="f.where.road" class="er-where-road">{{ f.where.road }}</span>
        <span v-if="f.where.rest" class="er-where-rest">{{ f.where.road ? "· " : "" }}{{ f.where.rest }}</span>
        <span v-if="f.where.loading" class="er-where-load">world {{ f.where.loading }}</span>
      </div>
      <div v-if="show.where === 'next' && f.where.warn" class="er-where-warn" :class="'er-lv-' + f.where.warn.level">
        <span class="er-where-dot"></span>
        <span>{{ f.where.warn.text || f.where.warn.label }}</span>
      </div>
    </div>

    <!-- 2 the timecard line under the stock countdown -->
    <div v-if="show.timecard" class="er-panel er-timecard">
      <div class="er-timecard-main">
      <div v-if="f.atcTime"><div class="er-label">Checked in</div><div class="er-mono">{{ fmt.clock(f.atcTime) }}</div></div>
      <div v-else-if="f.missedAtc"><div class="er-label">Time control</div><div class="er-mono er-warn">missed +60 s</div></div>
      <div v-else><div class="er-label">Start</div><div class="er-mono">on the line</div></div>
      <div><div class="er-label">Your start</div><div class="er-mono er-pink">{{ f.startAt ? fmt.clock(f.startAt) : "when you stop" }}</div></div>
      <div v-if="f.state === 'toStart'" class="er-timecard-hint">On the line, stopped: <span v-if="padOn" class="er-gl" v-html="glyphs('rb+y')"></span><span v-else class="er-kbd">Shift+E</span> skips the wait</div>
      </div>
      <div v-if="show.where === 'timecard'" class="er-where">
        <span class="er-where-pin"></span>
        <span v-if="f.where.road" class="er-where-road">{{ f.where.road }}</span>
        <span v-if="f.where.rest" class="er-where-rest">{{ f.where.road ? "· " : "" }}{{ f.where.rest }}</span>
        <span v-if="f.where.loading" class="er-where-load">world {{ f.where.loading }}</span>
      </div>
      <div v-if="show.where === 'timecard' && f.where.warn" class="er-where-warn" :class="'er-lv-' + f.where.warn.level">
        <span class="er-where-dot"></span>
        <span>{{ f.where.warn.text || f.where.warn.label }}</span>
      </div>
    </div>

    <!-- 3 the big numeral for the last seconds, GO, the jump start -->
    <div v-if="show.bigCount" class="er-bigcount">{{ f.countdown }}</div>
    <div v-else-if="show.go" class="er-bigcount er-go">GO</div>
    <!-- (ui revamp) the jump start as a red flag line, the in-drive flag's shape, not a red box -->
    <div v-if="show.jump" class="er-jump"><b>Jump start</b><span class="er-jump-p">+10 s</span><small>You moved before GO. The clock runs from your start time.</small></div>

    <!-- 3b on stage there is no panel of ours: the same line is the thin sliver beside the stage time, under
         the progress bar (18 px, between the bar's art at 68 and the blue block's foot at ~86) -->
    <div v-if="show.where === 'sliver'" class="er-sliver">
      <span class="er-where-pin"></span>
      <span v-if="f.where.road" class="er-where-road">{{ f.where.road }}</span>
      <span v-if="f.where.rest" class="er-sliver-rest">{{ f.where.road ? "· " : "" }}{{ f.where.rest }}</span>
      <span class="er-sliver-gap"></span>
      <span v-if="f.where.loading" class="er-where-load">{{ f.where.loading }}</span>
      <span v-if="f.where.warn" class="er-sliver-warn" :class="'er-lv-' + f.where.warn.level">
        <span class="er-where-dot"></span>{{ f.where.warn.label }}
      </span>
    </div>

    <!-- 3c a problem the recce found with the road ahead (hudFrame.recceFlag): a small flag under the progress bar,
         beside the stage clock. Never over the road; nothing at all while the recce is fine. -->
    <div v-if="show.recceFlag && f.recceFlag" class="er-recce-flag" :class="'er-lv-' + f.recceFlag.level">
      <svg width="14" height="16" viewBox="0 0 14 16"><path d="M2 1 V15" stroke="currentColor" stroke-width="2" /><path d="M3 2 H12 L9.5 5.5 L12 9 H3 Z" fill="currentColor" /></svg>
      <span>{{ f.recceFlag.text }}</span>
    </div>

    <!-- 4 km done beside the stock progress bar; off route in the bar's place -->
    <!-- (rally loop) the quarter splits as ticks on the stock progress bar's track, blue once passed -->
    <div v-if="splitTicks.length && (show.km || (show.finish && f.state === 'toStop'))" class="er-ticks">
      <span v-for="t in splitTicks" :key="t" class="er-tick" :class="{ 'er-tick-past': donePct >= t }" :style="{ left: (t * 100) + '%' }"></span>
    </div>
    <!-- (rally loop) a split just passed, under the stage clock for the 5 s Lua keeps ours.split up -->
    <div v-if="split && (show.km || show.offRoute)" class="er-split">
      <div class="er-split-l">Split {{ split.n }}</div>
      <div class="er-split-row">
        <span class="er-split-t">{{ fmt.time(split.timeS) }}</span>
        <span v-if="typeof split.gapS === 'number'" class="er-split-gap" :class="split.gapS < 0 ? 'er-best' : 'er-slower'">{{ fmt.delta(split.gapS) }}</span>
      </div>
    </div>
    <div v-if="show.km" class="er-km">{{ fmt.lenValue(f.doneM, units) }} <small>/ {{ fmt.len(f.totalM, units) }}</small></div>
    <div v-if="show.offRoute" class="er-offroute">
      <div class="er-arrow">
        <svg width="44" height="44" viewBox="0 0 44 44" :style="{ transform: `rotate(${f.backBearing || 0}deg)` }">
          <path d="M22 4 L36 24 L27 24 L27 40 L17 40 L17 24 L8 24 Z" fill="currentColor" />
        </svg>
      </div>
      <span class="er-off-w">OFF ROUTE</span>
      <span class="er-off-d">{{ fmt.dist(f.offM, units) }}</span>
      <span class="er-off-s">· {{ wayBack }}</span>
    </div>

    <!-- 5 the flying finish (1.6.2, #17: no longer an 800 px card mid-screen, over the road at the line): in the
         top bar beside the stage clock, where the km readout was. A few seconds larger (show.finish 'big'), then
         tucked to the bar's own height (show.finish 'tucked') until the stop control. hudFrame.finishPhase. -->
    <div v-if="show.finish && fin" class="er-finish" :class="show.finish === 'big' ? 'er-fin-big' : 'er-fin-tucked'">
      <div class="er-finish-head">
        <span class="er-finish-l">{{ show.finish === "big" ? `${fmt.ssName(stage)} · finish` : "Finish" }}</span>
        <span v-if="fin.penalty > 0 && show.finish === 'big'" class="er-finish-pen">incl. +{{ Math.round(fin.penalty) }} s {{ penWords }}</span>
      </div>
      <div class="er-finish-row">
        <span class="er-finish-t">{{ fmt.time(fin.time) }}</span>
        <span v-if="fin.newBest" class="er-delta er-best">{{ fin.first ? "First time" : fmt.delta(fin.delta) + (show.finish === "big" ? " · New best" : " best") }}</span>
        <!-- (labelled: an amber "+2.1 s" alone, beside the yellow penalty words, read as one more penalty) -->
        <span v-else class="er-delta er-slower">{{ fmt.delta(fin.delta) }}<small>vs best</small></span>
      </div>
    </div>

    <!-- 6 a Route to start armed, the run before it over (its results card up): one line in the rally block's
         corner. With no run our HUD is off screen, and main.lua says it in the game's Messages app instead. -->
    <!-- (rally loop) on a timed road section the line's words are Lua's ("due 18:50 · 6:12 left"); the app only
         colours it from ours.rally.transit: amber under a minute left, red once late, with a bar under the line -->
    <div v-if="show.approach && f.approach" class="er-panel er-approach" :class="transitLevel && 'er-tr-' + transitLevel">
      <span class="er-approach-l">{{ f.approach.label || "Route" }}</span>
      <span class="er-approach-n">{{ f.approach.name }}</span>
      <span v-if="f.approach.distM !== null && f.approach.distM !== undefined" class="er-approach-d">{{ fmt.len(f.approach.distM, units) }}</span>
      <span class="er-approach-s">{{ f.approach.sub || "gets ready as you arrive" }}</span>
    </div>

    <!-- 7 (1.7.0, #27) the controls for now, a quiet strip at the foot of the screen: keys, then what they do -->
    <div v-if="show.hints && hintsNow.length" class="er-hints">
      <span v-for="(h, i) in hintsNow" :key="i" class="er-hint"><span v-if="padOn" class="er-gl" v-html="glyphs(h.pad)"></span><span v-else class="er-hint-k">{{ h.keys }}</span>{{ h.what }}</span>
    </div>

    <div v-if="f.preview && f.previewLabel" class="er-preview">HUD preview: {{ f.previewLabel }}</div>
  </div>
</template>

<script setup>
import { ref, computed } from "vue"
import { useStreams } from "@/services/events"
import * as fmt from "./format.js"
import useControls from "@/services/controls"
import { glyphs } from "./padGlyph.js"
// (a controller in use: no keyboard key in the hint; the game's own flag, as app.earthRallyResults.vue reads it)
const controls = useControls()
const padOn = computed(() => !!(controls && controls.focusIfController))
// the strip's hints for the device in use: a pad's only where it has a button
const hintsNow = computed(() => hints.value.filter(h => h && (padOn.value ? h.pad : h.keys)))

const f = ref(null)
useStreams(["earthRally"], streams => {
  if (streams.earthRally) f.value = streams.earthRally
})

// (an empty Lua table can arrive as [] or {})
const show = computed(() => (f.value && f.value.show && !Array.isArray(f.value.show) ? f.value.show : {}))
const stage = computed(() => (f.value && f.value.stage) || {})
const units = computed(() => (f.value && f.value.units) || "km")
const fin = computed(() => f.value && f.value.finish)
const hints = computed(() => {
  const h = f.value && f.value.hints
  return h ? (Array.isArray(h) ? h : Object.values(h)) : []
})

// (rally loop) every field below is absent on an untimed rally or a stage without splits: nothing new draws then
// a Lua list can arrive as [] or as {} with keys
const listOf = v => (Array.isArray(v) ? v : (v && typeof v === "object" ? Object.values(v) : []))
const split = computed(() => {
  const s = f.value && f.value.split
  return s && typeof s === "object" && !Array.isArray(s) && s.n ? s : null
})
const splitTicks = computed(() =>
  listOf(f.value && f.value.splitsAt).filter(t => typeof t === "number" && t > 0 && t < 1))
const donePct = computed(() => {
  const v = f.value
  return v && v.totalM > 0 ? (v.doneM || 0) / v.totalM : 0
})
// the road section's colour: 'red' late, 'amb' under a minute to the due time, null otherwise
const transitLevel = computed(() => {
  const r = f.value && f.value.rally
  const t = r && r.transit
  if (!t || typeof t !== "object") return null
  if (typeof t.late === "number" && t.late > 0) return "red"
  if (typeof t.leftS === "number" && t.leftS < 60) return "amb"
  return null
})

const wayBack = computed(() => {
  const b = f.value && f.value.backBearing
  if (b === null || b === undefined) return "back to the route"
  const a = Math.abs(b)
  if (a > 120) return "turn back"
  if (a < 30) return "the route is ahead"
  return b < 0 ? "the route is to your left" : "the route is to your right"
})

const penWords = computed(() => {
  const p = (fin.value && fin.value.penalties) || {}
  const w = []
  if (p.jumpStart) w.push("jump start")
  if (p.late) w.push("late")
  if (p.resets) w.push(p.resetCount === 1 ? "1 reset" : `${p.resetCount} resets`)
  if (p.missedAtc) w.push("missed time control")
  return w.join(", ")
})
</script>

<style lang="scss" scoped>
.er-hud {
  /* Earth Rally design tokens ("road book", docs/mockups-ui-revamp): one copy per root, kept identical by
     tests/test_ui_tokens.py */
  --er-ink: #f4f1ea;
  --er-ink-2: #d9d5cc;
  --er-muted: #b9b5ac;
  --er-dim: #86827a;
  --er-faint: #5b5750;
  --er-orange: #f26b1d;
  --er-orange-500: #c75b1e;
  --er-orange-ink: #ff8a45;
  --er-faster: #4cc38a;
  --er-faster-ink: #7fd8a9;
  --er-slower: #f0544a;
  --er-slower-ink: #ff7d74;
  --er-flag: #f2b33d;
  --er-flag-ink: #f6c766;
  --er-on-light: #15130f;
  --er-panel: #0e0f11;
  --er-panel-2: #1c1d20;
  --er-tarmac: #8c939d;
  --er-gravel: #c9a26b;
  --er-dirt: #8b5e3c;
  --er-snow: #dde7f0;
  --er-dash: rgba(66, 70, 81, 0.8);
  position: absolute;
  inset: 0;
  pointer-events: none;
  color: var(--er-ink);
  font-family: "Noto Sans", sans-serif;
  font-size: 16px;
  overflow: hidden;
}
.er-panel { position: absolute; background: var(--er-dash); border-radius: 0.5rem; }
.er-label { font-size: 12px; text-transform: uppercase; letter-spacing: 0.06em; opacity: 0.85; }
.er-muted { color: var(--er-muted); font-weight: 600; }
.er-pink { color: var(--er-ink); font-family: "Overpass Mono", monospace; font-weight: 700; }
.er-mono { font-family: "Overpass Mono", monospace; font-weight: 700; font-size: 24px; }
.er-warn { color: var(--er-flag-ink); }
.er-badge { display: inline-flex; align-items: center; border-radius: 10px; font-weight: 700; padding: 2px 12px; font-size: 26px; }
.er-tc { background: var(--er-orange); color: var(--er-on-light); }
.er-kbd { font-family: "Overpass Mono", monospace; font-weight: 700; padding: 1px 8px; border-radius: 4px; background: var(--er-ink); color: var(--er-on-light); }


/* the rally block lives in the top left corner, hard against the edge, as the stage clock and progress meter do
   (the user, 2026-11-13). .er-next and .er-timecard never show at once (hudFrame: show.next is the drive to the
   stage, show.timecard the start line), so they share the corner. */
/* The panel's rows: where you are, and BeamNG.Earth's warning. Rows of the same panel, divided by a hairline --
   BeamNG.Earth's own strips are off screen during a stage (earthAdapter.holdStrips) and three boxes at three
   widths in three styles was the thing the user objected to. */
.er-where {
  border-top: 1px solid rgba(255, 255, 255, 0.12); padding: 7px 20px;
  display: flex; align-items: center; gap: 10px; font-size: 16px; color: var(--er-muted-c, var(--er-muted));
  .er-where-pin { width: 7px; height: 7px; border-radius: 50%; background: currentColor; opacity: .7; flex: none; }
  .er-where-road { color: var(--er-ink); font-weight: 600; white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .er-where-rest { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .er-where-load { margin-left: auto; font: 600 15px "Overpass Mono", monospace; color: var(--er-flag); flex: none; }
}
.er-where-warn {
  border-top: 1px solid rgba(242, 179, 61, 0.35); background: rgba(104, 72, 8, 0.55);
  padding: 8px 20px; display: flex; gap: 10px; font-size: 15px; line-height: 1.3; color: var(--er-flag-ink);
  .er-where-dot { width: 8px; height: 8px; border-radius: 50%; background: var(--er-flag); flex: none; margin-top: 5px; }
  &.er-lv-error { border-top-color: rgba(240, 84, 74, 0.45); background: rgba(104, 20, 20, 0.6); color: var(--er-slower-ink);
    .er-where-dot { background: var(--er-slower-ink); } }
}

/* On stage there is no panel of ours, so the same line is the sliver between the progress bar's art (ends at 68)
   and the foot of the blue stage time (~86): 18 px, beside the timer rather than under it. No sentence fits here,
   so the warning is a dot of its level's colour and a word (hudFrame.WARN_WORDS). */
.er-sliver {
  position: absolute; left: 288px; top: 68px; width: 780px; height: 18px;
  background: rgba(0, 0, 0, 0.8); border-radius: 0 0 0.3rem 0.3rem;
  display: flex; align-items: center; gap: 8px; padding: 0 14px;
  font: 500 13px/1 "Noto Sans", sans-serif; color: var(--er-muted-c, var(--er-muted));
  .er-where-pin { width: 5px; height: 5px; }
  .er-where-road { white-space: nowrap; }
  .er-sliver-rest { white-space: nowrap; overflow: hidden; text-overflow: ellipsis; }
  .er-sliver-gap { margin-left: auto; }
  .er-where-load { font: 600 12px "Overpass Mono", monospace; color: var(--er-flag); flex: none; margin-left: 0; }
  .er-sliver-warn { display: flex; align-items: center; gap: 6px; flex: none; font-weight: 600; color: var(--er-flag);
    .er-where-dot { width: 7px; height: 7px; border-radius: 50%; background: var(--er-flag); flex: none; margin-top: 0; }
    &.er-lv-error { color: var(--er-slower-ink); .er-where-dot { background: var(--er-slower-ink); } }
    &.er-lv-info { color: var(--er-muted-c, var(--er-muted)); .er-where-dot { background: currentColor; } } }
}

/* Under the sliver (or the off-route bar, 96 px), at the progress bar's left edge: as far from the road as the
   stage apps are. */
.er-recce-flag {
  /* (overlap pass, 2026-12-02) ends at 728, short of the stock countdown's box (735) that is up with it on the line;
     a long flag wraps rather than running under it */
  position: absolute; left: 288px; top: 104px; max-width: 440px; box-sizing: border-box;
  display: flex; align-items: center; gap: 8px; padding: 5px 14px; border-radius: 0.3rem;
  background: rgba(0, 0, 0, 0.8); border-left: 4px solid var(--er-flag); color: var(--er-flag);
  font: 600 15px/1.2 "Noto Sans", sans-serif;
  svg { flex: none; }
  span { color: var(--er-flag-ink); }
  &.er-lv-error { border-left-color: var(--er-slower-ink); color: var(--er-slower-ink); span { color: var(--er-slower-ink); } }
}

.er-next {
  left: 0; top: 0; width: 750px; padding: 0; overflow: hidden;
}
.er-next-main {
  padding: 14px 20px 16px;
  display: grid; grid-template-columns: 170px 1fr; gap: 6px 22px;
  .er-next-clock {
    grid-row: span 2; display: flex; flex-direction: column; align-items: center; justify-content: center;
    border-right: 1px solid rgba(255, 255, 255, 0.15); padding-right: 18px;
    .er-pink { font-size: 32px; }
  }
  .er-next-what { font-size: 30px; font-weight: 700; line-height: 1.2; }
  .er-sub { font-size: 22px; font-weight: 500; color: var(--er-muted); }
  .er-next-to { display: flex; align-items: center; gap: 16px; }
  .er-big-dist { font-family: "Overpass Mono", monospace; font-size: 40px; font-weight: 700; white-space: nowrap; }
  .er-next-text { font-size: 18px; line-height: 1.3; color: var(--er-ink); }
}

.er-timecard {
  left: 0; top: 0; width: 450px; padding: 0; overflow: hidden;
}
.er-timecard-main {
  padding: 10px 16px;
  display: grid; grid-template-columns: 1fr 1fr; gap: 4px;
  .er-timecard-hint { grid-column: span 2; font-size: 15px; color: var(--er-ink-2); padding-top: 4px; }
}

.er-bigcount {
  /* (from 420: clear of the stock countdown's box, 92-392, and the pacenote cards, 189-405) */
  position: absolute; left: 0; right: 0; top: 420px; text-align: center;
  font: 800 220px/1 "Noto Sans", sans-serif;
  text-shadow: 0 4px 30px rgba(0, 0, 0, 0.7);
  &.er-go { color: var(--er-faster); }
}
.er-jump {
  position: absolute; left: 50%; transform: translateX(-50%); top: 670px; max-width: 760px; box-sizing: border-box;
  display: flex; flex-wrap: wrap; align-items: baseline; gap: 0 14px; padding: 12px 22px; border-radius: 0.3rem;
  background: rgba(14, 15, 17, 0.88); border-left: 6px solid var(--er-slower);
  font-size: 34px; color: var(--er-slower-ink);
  b { font-weight: 800; }
  .er-jump-p { font: 700 34px "Overpass Mono", monospace; color: var(--er-ink); }
  small { flex-basis: 100%; font-size: 18px; color: var(--er-ink-2); }
}

/* beside the stock progress bar (our layout: left 288, top 0, 780 wide). Move the bar in
   earthRallyStage.uilayout.json and this and .er-offroute below have to move with it. */
.er-km {
  position: absolute; left: 1068px; top: 0; height: 68px; padding: 0 16px; background: rgba(0, 0, 0, 0.8);
  display: flex; align-items: center; gap: 8px; font: 700 28px "Overpass Mono", monospace;
  border-left: 1px solid rgba(255, 255, 255, 0.1);
  small { font-size: 17px; color: var(--er-muted); font-weight: 600; }
}
/* (rally loop) the split ticks over the stock bar's track: its widget (rallyLoop DistanceWidgetSVGRect) pads 4 px,
   then 20 px left and 26 px right, and centres the track in a 60 px row -- x 312 to 1038, y 34 on our layout */
.er-ticks {
  position: absolute; left: 312px; top: 34px; width: 726px; height: 0;
  .er-tick { position: absolute; top: 0; width: 3px; height: 16px; transform: translate(-50%, -50%); background: var(--er-ink); }
  .er-tick-past { background: var(--er-orange); }
}
/* a split just passed: under the stage clock (288 wide), clear of the visual pacenotes at 17.5 % (189 px). The
   clock's foot was taken for ~86 and the card covered it (the owner, 2026-12-02): now from 124, compact, to ~186 */
.er-split {
  position: absolute; left: 0; top: 124px; width: 288px; box-sizing: border-box; padding: 5px 14px 6px;
  background: rgba(0, 0, 0, 0.8); border-bottom: 3px solid var(--er-orange); border-radius: 0 0 0.5rem 0;
  .er-split-l { font-size: 13px; letter-spacing: 0.12em; text-transform: uppercase; color: var(--er-muted); }
  .er-split-row { display: flex; align-items: center; gap: 12px; margin-top: 2px; white-space: nowrap; }
  .er-split-t { font: 700 26px/1.1 "Overpass Mono", monospace; }
  .er-split-gap { font-size: 18px; font-weight: 700; padding: 2px 9px; border-radius: 4px; }
}
.er-offroute {
  position: absolute; left: 288px; top: 0; width: 780px; height: 96px; background: rgba(242, 179, 61, 0.95); color: var(--er-on-light);
  display: flex; align-items: center; gap: 22px; padding: 0 26px;
  .er-arrow { width: 70px; height: 70px; border-radius: 50%; background: var(--er-on-light); color: var(--er-flag); display: flex; align-items: center; justify-content: center; }
  .er-off-w { font-size: 40px; font-weight: 800; letter-spacing: 0.04em; }
  .er-off-d { font: 700 40px "Overpass Mono", monospace; }
  .er-off-s { font-size: 26px; font-weight: 600; }
}

/* the flying finish, in the top bar beside the progress bar (left 1068: where .er-km sits on the stage; free once
   past the finish) and short of the stock topLeftApps at 1467, so 399 px at most; 90 px tall at most, as the stock
   RallyCountdown's panel (SLOW / STOP and the distance to the stop control) starts at top 92 and reaches x 1185.
   Clear of the road. */
.er-finish {
  position: absolute; left: 1068px; top: 0; width: 399px; box-sizing: border-box; overflow: hidden;
  background: rgba(0, 0, 0, 0.8); border-left: 1px solid rgba(255, 255, 255, 0.1);
  border-bottom: 3px solid var(--er-orange); border-radius: 0 0 0.5rem 0;
  transition: height 0.4s ease, padding 0.4s ease;
  .er-finish-head { display: flex; align-items: baseline; gap: 12px; min-width: 0; }
  .er-finish-l { letter-spacing: 0.12em; text-transform: uppercase; color: var(--er-muted); white-space: nowrap;
    overflow: hidden; text-overflow: ellipsis; min-width: 0; }
  .er-finish-row { display: flex; align-items: center; gap: 14px; white-space: nowrap; }
  .er-finish-t { font-family: "Overpass Mono", monospace; font-weight: 700; line-height: 1; transition: font-size 0.4s ease; }
  .er-finish-pen { margin-left: auto; font-size: 14px; color: var(--er-flag-ink); white-space: nowrap; flex: none; }
  .er-delta { margin-top: 0; }
}
.er-fin-big {
  height: 90px; padding: 8px 18px 0;
  .er-finish-head { margin-bottom: 4px; }
  .er-finish-l { font-size: 13px; }
  .er-finish-t { font-size: 50px; }
  .er-delta { font-size: 20px; padding: 3px 10px; border-radius: 6px; }
}
.er-fin-tucked {
  width: auto; max-width: 399px; height: 68px; padding: 0 18px; display: flex; align-items: center; gap: 12px;
  border-bottom-width: 2px;
  .er-finish-l { font-size: 12px; flex: none; }
  .er-finish-t { font-size: 28px; }
  .er-delta { font-size: 16px; padding: 2px 8px; border-radius: 5px; }
  .er-finish-row { gap: 10px; }
}
.er-slower small { font-size: 0.7em; font-weight: 600; margin-left: 0.4em; opacity: 0.8; }
.er-approach {
  left: 0; top: 0; max-width: 750px; padding: 10px 20px; display: flex; align-items: baseline; gap: 12px;
  white-space: nowrap; overflow: hidden;
  .er-approach-l { font-size: 12px; text-transform: uppercase; letter-spacing: 0.06em; color: var(--er-muted); }
  .er-approach-n { font-size: 20px; font-weight: 700; overflow: hidden; text-overflow: ellipsis; min-width: 0; }
  .er-approach-d { font: 700 20px "Overpass Mono", monospace; color: var(--er-ink); flex: none; }
  .er-approach-s { font-size: 15px; color: var(--er-ink); flex: none; }
  &.er-tr-amb { box-shadow: inset 0 -3px 0 var(--er-flag-ink); .er-approach-s { color: var(--er-flag-ink); font-weight: 700; } }
  &.er-tr-red { box-shadow: inset 0 -3px 0 var(--er-slower); .er-approach-s { color: var(--er-slower); font-weight: 700; } }
}
/* (ui revamp) gained on your best green, lost red: a tint and the colour, as on the finish card and the menu */
.er-delta { display: inline-block; margin-top: 8px; font-size: 34px; font-weight: 700; padding: 4px 18px; border-radius: 4px; }
.er-best { background: rgba(76, 195, 138, 0.16); color: var(--er-faster-ink); }
.er-slower { background: rgba(240, 84, 74, 0.16); color: var(--er-slower-ink); }

.er-gl { display: inline-flex; align-items: center; margin-right: 6px; font-size: 16px; vertical-align: middle; }
.er-hints {
  /* (from 76: above BeamNG.Earth's status strip, 64 high in the bottom left corner, when it is up) */
  position: absolute; left: 20px; bottom: 76px; display: flex; gap: 18px; padding: 6px 12px; border-radius: 4px;
  background: rgba(0, 0, 0, 0.45); color: var(--er-ink); font-size: 14px; white-space: nowrap;
  .er-hint-k { font: 700 13px "Overpass Mono", monospace; padding: 1px 6px; margin-right: 6px; border-radius: 3px;
    background: rgba(255, 255, 255, 0.14); }
}
.er-preview {
  position: absolute; left: 50%; transform: translateX(-50%); bottom: 90px; padding: 6px 14px; border-radius: 4px;
  background: rgba(255, 250, 150, 0.95); color: #222; font-weight: 600;
}
</style>
