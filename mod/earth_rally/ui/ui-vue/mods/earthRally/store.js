// Earth Rally's menu: the state shared by its page (EarthRally.vue, a route of its own) and its pause-menu
// card (EarthRallyTab.vue). Lua side: lua/ge/extensions/earthRally/main.lua
// (uiState, uiSeason, uiRally, uiStage, uiAction, uiSet), as BeamNG.Earth's settings pages talk to its settings.lua.
import { ref } from "vue"

export const state = ref({})          // earthRally_main.uiState(): rallies, settings, the run, the recce, ...
export const season = ref(null)       // earthRally_main.uiSeason(id)
export const rally = ref(null)        // earthRally_main.uiRally(id)
export const stage = ref(null)        // earthRally_main.uiStage(eventId, stageId)
export const busyMsg = ref("")        // the last button's answer

export function engineLua(script, cb) {
  if (!window.bngApi || !window.bngApi.engineLua) return
  window.bngApi.engineLua(script, cb)
}
const q = v => JSON.stringify(v === undefined || v === null ? null : v).replace(/^null$/, "nil")
const luaValue = v => (typeof v === "boolean" || typeof v === "number") ? String(v) : JSON.stringify(String(v))

// (an empty Lua table can arrive as {} or [])
export function arr(x) {
  if (Array.isArray(x)) return x
  if (x && typeof x === "object") return Object.values(x)
  return []
}

let helperClosing = false   // (#77: a poll's answer from before the close must not bring the pop-up back)
let nameLater = false       // (the name pop-up's Later: the same)
export function refreshState(cb) {
  engineLua("earthRally_main and earthRally_main.uiState() or nil", s => {
    if (s && helperClosing) s.helperPrompt = null
    if (s && nameLater) s.namePrompt = null
    if (s) state.value = s
    if (cb) cb(s)
  })
}
export function takeOpenAt(cb) {
  engineLua("earthRally_main and earthRally_main.uiOpenAt() or nil", at => cb(at))
}
export function loadSeason(id) {
  engineLua(`earthRally_main and earthRally_main.uiSeason(${q(id)}) or nil`, r => { if (r) season.value = r })
}
// cb(r): once, with the answer (the page uses it to open a one-stage rally straight on its stage)
export function loadRally(id, cb) {
  engineLua(`earthRally_main and earthRally_main.uiRally(${q(id)}) or nil`, r => {
    if (r) rally.value = r
    if (cb) cb(r)
  })
}
// pass: the leaderboard's pass ("SS4"), or nothing for the one you place best on
export function loadStage(eventId, stageId, pass) {
  engineLua(`earthRally_main and earthRally_main.uiStage(${q(eventId)}, ${q(stageId)}, ${q(pass)}) or nil`, s => { if (s) stage.value = s })
}

// A button: drive / route / recce / autoRecce / autoRecceStop / reset / recceSave / recceSaveAnyway /
// recceCancel / abort / openFolder / rescan
export function action(what, eventId, stageId, cb) {
  busyMsg.value = ""
  engineLua(`earthRally_main and earthRally_main.uiAction(${q(what)}, ${q(eventId)}, ${q(stageId)}) or nil`, r => {
    busyMsg.value = (r && r.message) || ""
    refreshState()
    if (cb) cb(r)
  })
}

// (#51) One selection for the mouse and the controller: the pointer moving onto a selectable tile, card, row or
// choice gives it the focus, which is what the controller moves on from and what the orange outline is drawn on
// (:focus only, never :hover). mousemove rather than mouseover: a list scrolled by the stick under a still pointer
// must not take the controller's selection away, so only a real move counts.
let lastXY = ""
export function pointTo(e) {
  const xy = `${e.screenX},${e.screenY}`
  if (xy === lastXY) return
  lastXY = xy
  const el = e.target && e.target.closest ? e.target.closest("[bng-nav-item]") : null
  if (el && el !== document.activeElement && el.focus) el.focus({ preventScroll: true })
}
// The real focus on a game button (BngButton's element) that comes up later than its page: a v-bng-ui-nav-focus
// acts only as its page comes up, and only with a controller in use (#61, #71)
export function focusButton(b) {
  const el = b && (b.getElement ? b.getElement() : b.$el)
  if (el && el.focus && el !== document.activeElement) el.focus({ preventScroll: true })
}

// ---- the full rally (1.7.0): its start screen, its time card, its buttons (main.lua uiRallyStart / uiRallyCard /
// uiRallyAction)
export const rallyStart = ref(null)
export const rallyCard = ref(null)
// (a flat table of strings, numbers and booleans as a Lua table literal)
const luaObj = o => "{" + Object.entries(o || {}).filter(([, v]) => v !== null && v !== undefined)
  .map(([k, v]) => `${k}=${luaValue(v)}`).join(",") + "}"
export function loadRallyStart(id) {
  engineLua(`earthRally_main and earthRally_main.uiRallyStart(${q(id)}) or nil`, r => { if (r) rallyStart.value = r })
}
export function loadRallyCard(cb) {
  engineLua("earthRally_main and earthRally_main.uiRallyCard() or nil", r => {
    if (r) rallyCard.value = r
    if (cb) cb(r)
  })
}
// what: start (opts: mode, class, cancelled) / resume / go / quit / abandon / endNew / endDrive (#71: a finished
// rally closed, then Home or free roam). cb(r): r.view is the page to show next.
export function rallyAction(what, id, opts, cb) {
  busyMsg.value = ""
  engineLua(`earthRally_main and earthRally_main.uiRallyAction(${q(what)}, ${q(id)}, ${luaObj(opts)}) or nil`, r => {
    busyMsg.value = (r && !r.ok && r.message) || ""
    refreshState()
    if (cb) cb(r || {})
  })
}

// Home and Drive rally (1.7.0, #39): the rallies that can run as a full rally, each with its saved and finished full
// rally, and the one under way (menu.lua, M.drive). Asked for as those pages open, not polled: it reads save files.
export const drive = ref(null)
export function loadDrive(cb) {
  engineLua("earthRally_main and require('earthRally/menu').drive() or nil", r => {
    if (r) drive.value = r
    if (cb) cb(r)
  })
}

export function setSetting(key, value) {
  engineLua(`earthRally_main and earthRally_main.uiSet(${q(key)}, ${luaValue(value)}) or nil`, r => {
    if (r && r.settings && state.value.settings) state.value.settings.settings = r.settings
  })
}

// The game's co-driver settings (codriver.lua): key = voice / style / timing / audio / visual.
// cb(r) after the answer (r is nil when nothing answered).
export function setCodriver(key, value, cb) {
  engineLua(`earthRally_main and earthRally_main.uiCodriverSet(${q(key)}, ${luaValue(value)}) or nil`, r => {
    if (r && r.codriver) state.value.codriver = r.codriver
    if (cb) cb(r)
  })
}

// The game's vehicle picker at the main menu: purpose 'start' (a new rally's car), 'resume' (a saved rally's car
// found once) or 'stage' (a stage's car, stageId). The menu comes back by itself.
export function pickCar(eventId, purpose, stageId) {
  engineLua(`earthRally_main and earthRally_main.uiPickCar(${q(eventId)}, ${q(purpose)}, ${q(stageId)}) or nil`, r => {
    busyMsg.value = (r && !r.ok && r.message) || ""
  })
}

// Stats and Report a problem (+stats; main.lua uiStats): what = yes / no / shown / openFolder / report.
// a, b: for report, what the player wrote and whether to save the log. (Cut at 4000 without splitting an emoji.)
const luaText = v => JSON.stringify(String(v || "").replace(/[\u0000-\u0009\u000b-\u001f]/g, " ").slice(0, 4000).replace(/[\ud800-\udbff]$/, ""))
export function statsAction(what, a, b, cb) {
  engineLua(`earthRally_main and earthRally_main.uiStats(${q(what)}, ${luaText(a)}, ${b ? "true" : "false"}) or nil`, r => {
    if (r && r.stats) state.value = Object.assign({}, state.value, { stats: r.stats })
    if (cb) cb(r)
  })
}

// The Leaderboards helper pop-up (#77; main.lua uiHelperPrompt): Got it, with "Don't show this again" or not.
export function helperPromptClose(dontShow) {
  helperClosing = true
  state.value = Object.assign({}, state.value, { helperPrompt: null })
  engineLua(`earthRally_main and earthRally_main.uiHelperPrompt("close", ${dontShow ? "true" : "false"}) or nil`, () => {
    helperClosing = false
    refreshState()
  })
}

// The Leaderboards helper installed from the game: Install next to the notice (main.lua uiHelperInstall). Leaderboards
// are turned on too.
export function helperInstall(cb) {
  engineLua(`earthRally_main and earthRally_main.uiHelperInstall() or nil`, r => {
    if (r && r.install) state.value = Object.assign({}, state.value, { helperInstall: r.install })
    refreshState()
    if (cb) cb(r)
  })
}

// The leaderboard name pop-up (main.lua namePromptWanted / uiNamePrompt): Later hides it until the next menu open.
// (Its Save is onlineName, below.)
export function namePromptLater() {
  nameLater = true
  state.value = Object.assign({}, state.value, { namePrompt: null })
  engineLua(`earthRally_main and earthRally_main.uiNamePrompt("later") or nil`, () => {
    nameLater = false
    refreshState()
  })
}

// view: the page to open at; none opens where the menu was left (EarthRally.vue's lastPlace)
export function openMenu(view, eventId) {
  engineLua(`if earthRally_main then earthRally_main.openMenu(${q(view)}, ${q(eventId)}) end`)
}

// Where the menu page was left: { view, sel, rallyTab }, kept here because the page itself is unmounted when the
// menu closes (this module lives as long as the UI does; a UI reload starts on Rallies again).
export const lastPlace = { at: null }
// Where the rally start screen was opened from, kept across the game's vehicle picker (the page is unmounted under it)
export const keep = { startFrom: null }
export function closeMenu() { engineLua("if earthRally_main then earthRally_main.closeMenu() end") }
// (the owner, 2026-12-02) in a level: the game's own pause menu, and the game's way back to its main menu
export function gameMenu() { engineLua("if earthRally_main then earthRally_main.uiGameMenu() end") }
export function mainMenu() { engineLua("if earthRally_main then earthRally_main.uiMainMenu() end") }
// (2026-11-26) the time card's Map: BeamNG.Earth's map, with a Rally menu button on it to come back
export function openMap() { engineLua("if earthRally_main then earthRally_main.openMap() end") }

// The poll while a page or card is open (a count: started / stopped by each)
let users = 0
let timer = null
export function startPolling() {
  if (users++ === 0) {
    refreshState()
    timer = setInterval(refreshState, 1000)
  }
}
export function stopPolling() {
  if (--users <= 0) {
    users = 0
    if (timer) clearInterval(timer)
    timer = null
  }
}

// ---- words and numbers (lengths in metres, times in seconds from Lua)
export const MILE_M = 1609.344
export function units() { return (state.value.settings && state.value.settings.settings && state.value.settings.settings.units) || "km" }
export function len(m) {
  if (m === null || m === undefined) return "–"
  return units() === "mi" ? `${(m / MILE_M).toFixed(1)} mi` : `${(m / 1000).toFixed(1)} km`
}
export function lenNum(m) { return ((m || 0) / (units() === "mi" ? MILE_M : 1000)).toFixed(1) }

// A height gained or lost over a stage (the Gain and Loss tiles), from the one distance setting units() already
// answers: metres in metric, feet in imperial, at the same 3.28084 the HUD's own format.js dist() uses -- no
// second setting and no second way of deciding.
//
// Rounded to the nearest 10 m, or the nearest 50 ft -- about the size of the figure's own uncertainty, and
// deliberately not dist()'s nearest 10 ft, which is three times finer than the metric step and would print a
// stage with nothing to climb as 0 m in metric and 10 ft in imperial. The two settings now agree about which
// stages are flat. The dash is "the line carries no heights"; no line at all is a dash on all three tiles.
export const FEET_PER_M = 3.28084
export function riseUnit() { return units() === "mi" ? "ft" : "m" }
export function riseNum(m) {
  if (m === null || m === undefined) return "–"
  return units() === "mi" ? String(Math.round(m * FEET_PER_M / 50) * 50) : String(Math.round(m / 10) * 10)
}
export function time(s) {
  if (s === null || s === undefined) return "–"
  const t = Math.round(s * 10) / 10
  const m = Math.floor(t / 60)
  const r = t - m * 60
  return `${m}:${r < 10 ? "0" : ""}${r.toFixed(1)}`
}
// A time that can run past the hour (a rally's total): 2:43:50.6, else as time()
export function longTime(s) {
  if (s === null || s === undefined) return "–"
  const t = Math.round(s * 10) / 10
  if (t < 3600) return time(t)
  const h = Math.floor(t / 3600)
  const m = Math.floor((t - h * 3600) / 60)
  const r = t - h * 3600 - m * 60
  return `${h}:${m < 10 ? "0" : ""}${m}:${r < 10 ? "0" : ""}${r.toFixed(1)}`
}
// (1.7.2) A wait in minutes and whole seconds: 0:49, 12:03 (the auto recce's download clock)
export function mmss(v) {
  const t = Math.max(0, Math.floor(v || 0))
  return `${Math.floor(t / 60)}:${String(t % 60).padStart(2, "0")}`
}
// A gap to the fastest: "+32.1", "+1:02.3"; nothing for the leader (boards.lua's gapText)
export function gap(s) {
  if (s === null || s === undefined || Math.abs(s) < 0.05) return ""
  const sign = s < 0 ? "-" : "+"
  const a = Math.abs(s)
  return sign + (a < 60 ? a.toFixed(1) : longTime(a))
}
// 1st, 2nd, 3rd, 11th, 23rd
export function ord(n) {
  if (n === null || n === undefined) return "–"
  const t = n % 100
  if (t >= 11 && t <= 13) return `${n}th`
  return n + ({ 1: "st", 2: "nd", 3: "rd" }[n % 10] || "th")
}
// Dates as the rally files write them ({ from, to }, "2026-02-06"): read as written, never through Date (a
// time zone would move a day). days(): "6–7 Feb", "30 Jan – 1 Feb" (withYear: "17–19 Apr 2026");
// months(): "Feb – Oct 2026".
const MONTHS = ["Jan", "Feb", "Mar", "Apr", "May", "Jun", "Jul", "Aug", "Sep", "Oct", "Nov", "Dec"]
function ymd(s) {
  const m = /^(\d{4})-(\d{2})-(\d{2})/.exec(s || "")
  return m ? { y: +m[1], m: +m[2] - 1, d: +m[3] } : null
}
export function days(dt, withYear) {
  const a = ymd(dt && (dt.from || dt.to))
  const b = ymd(dt && (dt.to || dt.from)) || a
  if (!a) return ""
  const y = withYear ? ` ${b.y}` : ""
  if (a.y === b.y && a.m === b.m) return a.d === b.d ? `${a.d} ${MONTHS[a.m]}${y}` : `${a.d}–${b.d} ${MONTHS[a.m]}${y}`
  if (a.y === b.y) return `${a.d} ${MONTHS[a.m]} – ${b.d} ${MONTHS[b.m]}${y}`
  return `${a.d} ${MONTHS[a.m]} ${a.y} – ${b.d} ${MONTHS[b.m]} ${b.y}`
}
export function months(dt) {
  const a = ymd(dt && (dt.from || dt.to))
  const b = ymd(dt && (dt.to || dt.from)) || a
  if (!a) return ""
  if (a.y === b.y && a.m === b.m) return `${MONTHS[a.m]} ${a.y}`
  if (a.y === b.y) return `${MONTHS[a.m]} – ${MONTHS[b.m]} ${a.y}`
  return `${MONTHS[a.m]} ${a.y} – ${MONTHS[b.m]} ${b.y}`
}
// A rally's name without its year, for the small places (a mosaic tile, "SnoDrift 11th")
export function shortName(n, dropRally) {
  let s = String(n || "").replace(/\s+\d{4}$/, "")
  if (dropRally) s = s.replace(/\s+Rally$/i, "")
  return s
}

export function when(iso) {
  if (!iso) return ""
  const d = new Date(iso)
  if (isNaN(d.getTime())) return iso
  const now = new Date()
  const hm = d.toLocaleTimeString([], { hour: "2-digit", minute: "2-digit" })
  if (d.toDateString() === now.toDateString()) return `Today, ${hm}`
  const y = new Date(now.getTime() - 86400000)
  if (d.toDateString() === y.toDateString()) return `Yesterday, ${hm}`
  return `${d.toLocaleDateString([], { day: "numeric", month: "short" })}, ${hm}`
}
export const STATUS = {
  ready: { label: "Ready", cls: "ready" },
  recce: { label: "Missing road segments", cls: "recce" },
  short: { label: "Recce stops short", cls: "recce" },
  none: { label: "Recce needed", cls: "none" },
  // One more state, while an auto recce runs: the pill itself is the progress (the page has no room for a second
  // line in a 58px row), so it carries the window count and fills to it. It answers the same question the others
  // do -- can I drive this stage? -- and an ending puts the pill back to one of them, never to a new one.
  working: { label: "Auto recce", cls: "working" },
}
// How an auto recce ended (autoRecce.lua's M.PARTIAL / M.NODATA / M.FAILED) -> the colour of the line under the
// card. No map data anywhere is grey on purpose: it is a normal outcome for ground never driven, not a failure,
// and the only red line on the page is the one where something actually went wrong.
// "SS2 · SS4 Wildcat" for the banners: the stage's real SS label from the Lua (menu.ssLabel), or its name alone on
// a stage the rally's itinerary never runs, or from a file with no label. Never an SS number made up here.
export function ssName(x) {
  if (!x) return ""
  return x.ssLabel ? `${x.ssLabel} ${x.stageName || ""}` : `${x.stageName || ""}`
}
export const AUTO_OUTCOME = { partial: "warn", nodata: "flat", failed: "err" }
export const RUN_WORDS = {
  travel: "going to the stage", anchor: "moving the world to the stage", build: "building the stage",
  place: "setting the car down", toAtc: "driving to the time control", toStart: "moving up to the start line",
  waitStart: "on the start line", running: "on the stage", toStop: "on to the stop control",
  finished: "stage done", failed: "stopped",
}

// ---- the online board (prototype; main.lua uiOnline / uiOnlineName, online.lua). Players' times, never the rally
// pack's real results (those are the offline board).
export function loadOnline(eventId, stageId, board, force, cb) {
  engineLua(`earthRally_main and earthRally_main.uiOnline(${q(eventId)}, ${q(stageId)}, ${q(board)}, ${force ? "true" : "false"}) or nil`,
    r => { if (cb) cb(r) })
}
export function onlineName(name, cb) {
  engineLua(`earthRally_main and earthRally_main.uiOnlineName(${q(name)}) or nil`, r => { if (cb) cb(r) })
}
// typing in a text box: the game's keys off meanwhile (as BeamNG.Earth's add-ons page does)
export function typing(on) { engineLua(`if setCEFTyping then setCEFTyping(${on ? "true" : "false"}) end`) }

// A stage's stored weather in a word ({ text, tempC, icon, night }, rallyRun.weatherWord) and its icon (the time card,
// the stage page's Weather row)
export function wxText(w) {
  const t = w.night && w.text === "clear" ? "clear night" : w.text
  if (w.tempC == null) return t
  // (miles on the Units setting: °F, as a player who drives in miles reads temperatures)
  const f = units() === "mi"
  const v = Math.round(f ? w.tempC * 9 / 5 + 32 : w.tempC)
  return `${t} · ${v < 0 ? "−" + -v : v} ${f ? "°F" : "°C"}`
}
const WX_CLOUD = '<path d="M6.5 15h11a4 4 0 0 0 .5-7.97A5.5 5.5 0 0 0 7.1 7.4 3.8 3.8 0 0 0 6.5 15z" fill="#aeb4be"/>'
export const WX_SVG = {
  sun: '<circle cx="12" cy="12" r="5" fill="#ffd36b"/><g stroke="#ffd36b" stroke-width="2" stroke-linecap="round"><path d="M12 2v2M12 20v2M2 12h2M20 12h2M4.9 4.9l1.4 1.4M17.7 17.7l1.4 1.4M4.9 19.1l1.4-1.4M17.7 6.3l1.4-1.4"/></g>',
  moon: '<path d="M15.5 3a8.5 8.5 0 1 0 5.6 14.9A7.2 7.2 0 0 1 15.5 3z" fill="#e8e4c8"/><circle cx="19" cy="6" r="1.1" fill="#e8e4c8"/>',
  cloud: '<path d="M6.5 19h11a4.5 4.5 0 0 0 .6-8.96A6 6 0 0 0 6.6 10.6 4.2 4.2 0 0 0 6.5 19z" fill="#c9ced6"/>',
  rain: WX_CLOUD + '<g stroke="#6fb0ff" stroke-width="2" stroke-linecap="round"><path d="M8 18l-1 3M12.5 18l-1 3M17 18l-1 3"/></g>',
  snow: WX_CLOUD + '<g fill="#eef3ff"><circle cx="7.5" cy="19" r="1.3"/><circle cx="12" cy="21" r="1.3"/><circle cx="16.5" cy="19" r="1.3"/></g>',
  storm: WX_CLOUD + '<path d="M12.5 14l-3 5h3l-1.5 4 4.5-6h-3l1.5-3z" fill="#ffd36b"/>',
  fog: '<g stroke="#c9ced6" stroke-width="2.4" stroke-linecap="round"><path d="M3 8h18M5 12.5h14M3 17h18"/></g>',
}
export const wxIcon = w => WX_SVG[w.icon] || WX_SVG.cloud

// A stage's surface in words (menu.lua M.surface: { main, parts = { { kind, from, to } }, mixed }): the main kind,
// then each other kind that is more than a tenth of the stage, with where when it is in one piece. lengthM places
// it in the player's units. "Gravel." / "Gravel. Tarmac for the first 0.5 mi." / "Gravel, some tarmac."
export const SURFACE_WORD = { tarmac: "Tarmac", gravel: "Gravel", dirt: "Dirt", snow: "Snow" }
export function surfaceText(sf, lengthM) {
  if (!sf || !sf.main || !SURFACE_WORD[sf.main]) return ""
  const parts = Array.isArray(sf.parts) ? sf.parts : []
  const out = [SURFACE_WORD[sf.main] + "."]
  const d = f => {
    if (!(lengthM > 0)) return `${Math.round(f * 100)}%`
    const v = (f * lengthM) / (units() === "mi" ? MILE_M : 1000)
    return `${v < 10 ? v.toFixed(1) : Math.round(v)} ${units()}`
  }
  for (const k of Object.keys(SURFACE_WORD)) {
    if (k === sf.main) continue
    const mine = parts.filter(p => p.kind === k)
    const share = mine.reduce((a, p) => a + (p.to - p.from), 0)
    if (share < 0.1) continue
    const w = SURFACE_WORD[k]
    if (mine.length === 1) {
      const p = mine[0]
      if (p.from <= 0.001) out.push(`${w} for the first ${d(p.to)}.`)
      else if (p.to >= 0.999) out.push(`${w} for the last ${d(1 - p.from)}.`)
      else if (lengthM > 0) out.push(`${w} from ${d(p.from).split(" ")[0]} to ${d(p.to)}.`)
      else out.push(`About ${Math.round(share * 100)}% ${w.toLowerCase()}.`)
    } else {
      out.push(`About ${Math.round(share * 100)}% ${w.toLowerCase()}.`)
    }
  }
  if (out.length === 1 && Array.isArray(sf.mixed) && sf.mixed.length) {
    return `${SURFACE_WORD[sf.main]}, some ${sf.mixed.map(k => (SURFACE_WORD[k] || k).toLowerCase()).join(" and ")}.`
  }
  return out.join(" ")
}
