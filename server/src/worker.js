// Earth Rally stats Worker (+stats). Takes the anonymous events the Python companion sends over HTTPS (plain HTTP is
// still accepted), stores them in D1, and answers the owner's dashboard. Setup: server/README.md. Privacy: PRIVACY.md.
//
//   POST /v1/events   { events: [...] }   from the companion, at most MAX_EVENTS a message
//   GET  /api/summary?days=30             the dashboard's numbers; needs  Authorization: Bearer <DASHBOARD_KEY>
//   GET/POST /api/board/...               the online board's moderation, passed on to its Worker (boardApi below);
//                                         needs the same DASHBOARD_KEY
//   GET  /dashboard, /dashboard.js       the owner's page and its script (src/dashboard.js); https only
//   GET  /traffic, /traffic.js           the same, for Earth Traffic (the header switches between the two mods)
//   GET  /                                one line saying what this is
//
// Earth Traffic (DeRamp/beamng-earth-traffic) shares this server: its posts carry app: "traffic" and go to its own
// tables, and it has a bug-report endpoint that opens GitHub issues. All of that is in traffic.js.
//
// Each event carries a session number: random, made new each time the game starts, never reused. One event does
// not: install_seen carries only the install number (random, kept on the player's PC from their Yes until a No),
// the versions and the day, sent once a session to count players. It goes to its own table, installs (one row per
// install and day, no row number, nothing in common with events), never to events, so players are counted but
// never tied to a session or a stage. Never stored: the IP address
// (never read here), headers, anything not in EVENTS.

import { DASHBOARD_HTML, DASHBOARD_JS } from "./dashboard.js"
import { TRAFFIC_HTML, TRAFFIC_JS } from "./traffic_dashboard.js"
import { postTrafficEvents, postReport, adminReport, trafficSummary, pruneTraffic } from "./traffic.js"

const MAX_BODY = 32 * 1024
const MAX_EVENTS = 50
const MAX_PER_SESSION = 1000
const KEEP_DAYS = 365
const REPO = "DeRamp/BeamNG.Earth.Rally"
const PRIVACY = `https://github.com/${REPO}/blob/main/PRIVACY.md`
const LOCAL = new Set(["localhost", "127.0.0.1", "[::1]"])

// event -> its own fields (the common ones: session, mod, game, earth, day)
const EVENTS = {
  session_start: [],
  stage_started: ["rally", "stage", "pass", "line"],
  stage_finished: ["rally", "stage", "pass", "result", "time_s", "resets", "line", "car", "cls"],
  rally_started: ["rally", "stages_total"],
  rally_finished: ["rally", "stages_done", "stages_total"],
  recce_done: ["result"],
  error: ["code", "module", "message"],
  install_seen: [],      // (no session: see clean)
}
// fields cut to other than 80 characters; message is error text the game cleaned (stats.lua cleanMessage)
const LENGTHS = { message: 200 }
const CLASSES = new Set(["stock", "open"])
const NUMBERS = { pass: [0, 999], time_s: [0, 86400], resets: [0, 9999], stages_total: [0, 999], stages_done: [0, 999] }
const COLUMNS = ["day", "event", "session", "mod", "game", "earth", "rally", "stage", "pass", "result", "time_s",
  "resets", "line", "stages_done", "stages_total", "code", "module", "message", "car", "cls"]
// (events.install, added 2026-11-18b, is never written: install_seen goes to installs)
const HEX32 = /^[0-9a-f]{32}$/

const text = (s, n = 80) => (typeof s === "string" || typeof s === "number") ? String(s).slice(0, n) : null
const today = () => new Date().toISOString().slice(0, 10)
const daysAgo = n => new Date(Date.now() - n * 86400000).toISOString().slice(0, 10)

// One event checked and cut down to its columns, or null.
export function clean(e) {
  if (!e || typeof e !== "object" || !EVENTS[e.event]) return null
  const install = e.event === "install_seen"
  // (install_seen: the install number and no session; every other event: a session and no install number)
  if (install ? (typeof e.install !== "string" || !HEX32.test(e.install))
    : (typeof e.session !== "string" || !HEX32.test(e.session))) return null
  // the player's day, unless it is far off (a wrong clock): then ours
  const day = typeof e.day === "string" && /^\d{4}-\d{2}-\d{2}$/.test(e.day) && e.day >= daysAgo(2) && e.day <= daysAgo(-2) ? e.day : today()
  if (install) return { day, event: e.event, install: e.install, mod: text(e.mod, 40), game: text(e.game, 40), earth: text(e.earth, 20) }
  const row = { day, event: e.event, session: e.session, mod: text(e.mod, 40), game: text(e.game, 40), earth: text(e.earth, 20) }
  for (const f of EVENTS[e.event]) {
    const v = e[f]
    if (v === undefined || v === null) continue
    if (NUMBERS[f]) {
      const n = Math.round(Number(v))
      if (Number.isFinite(n) && n >= NUMBERS[f][0] && n <= NUMBERS[f][1]) row[f] = n
    } else if (f === "cls") {
      if (CLASSES.has(v)) row[f] = v
    } else row[f] = text(v, LENGTHS[f])
  }
  return row
}

const json = (body, status = 200) => new Response(JSON.stringify(body), {
  status, headers: { "content-type": "application/json", "cache-control": "no-store" } })
const empty = status => new Response(null, { status })

async function readBody(req) {
  const len = Number(req.headers.get("content-length") || 0)
  if (len > MAX_BODY) return null
  const raw = await req.text()
  if (raw.length > MAX_BODY) return null
  try { return JSON.parse(raw) } catch { return null }
}

// A message can hold several sessions (events waiting from an earlier game). Each session is capped at
// MAX_PER_SESSION rows in all, so one broken client cannot fill the database; a session over it is skipped.
// install_seen goes to installs, once per install and day (INSERT OR IGNORE on its key), in a batch of its own.
async function postEvents(req, env) {
  const body = await readBody(req)
  if (body && body.app === "traffic") return postTrafficEvents(body, env)
  if (!body || !Array.isArray(body.events) || body.events.length > MAX_EVENTS) return empty(400)
  const rows = body.events.map(clean).filter(Boolean)
  const bySession = new Map(), installs = []
  const sql = `INSERT INTO events (${COLUMNS.join(", ")}) VALUES (${COLUMNS.map(() => "?").join(", ")})`
  const inserts = []
  for (const r of rows) {
    if (r.event === "install_seen") installs.push(env.DB.prepare("INSERT OR IGNORE INTO installs (install, day, mod, game, earth) VALUES (?, ?, ?, ?, ?)")
      .bind(r.install, r.day, r.mod ?? null, r.game ?? null, r.earth ?? null))
    else bySession.set(r.session, [...(bySession.get(r.session) || []), r])
  }
  for (const [session, mine] of bySession) {
    const { n } = await env.DB.prepare("SELECT COUNT(*) AS n FROM events WHERE session = ?").bind(session).first()
    if (n + mine.length > MAX_PER_SESSION) continue
    for (const r of mine) inserts.push(env.DB.prepare(sql).bind(...COLUMNS.map(c => r[c] ?? null)))
  }
  if (installs.length) await env.DB.batch(installs)
  if (inserts.length) await env.DB.batch(inserts)
  return empty(204)
}

function median(a) {
  if (!a.length) return null
  const s = [...a].sort((x, y) => x - y), m = s.length >> 1
  return s.length % 2 ? s[m] : Math.round((s[m - 1] + s[m]) / 2)
}

async function summary(url, env) {
  const days = Math.min(Math.max(Number(url.searchParams.get("days")) || 30, 1), KEEP_DAYS)
  const since = daysAgo(days - 1)
  const q = (sql, ...b) => env.DB.prepare(sql).bind(...b)
  // (every query reads by the day index or events_err: D1's free plan counts rows read, and the mod's own posts
  // stop when they run out)
  const [tot, daily, stages, times, rallies, mods, games, earths, errors, firsts, classes, cars, players, perDay] = await env.DB.batch([
    q(`SELECT
         (SELECT COUNT(DISTINCT session) FROM events WHERE day >= ?1) AS sessions,
         (SELECT COUNT(*) FROM events WHERE day >= ?1 AND event = 'stage_started') AS started,
         (SELECT COUNT(*) FROM events WHERE day >= ?1 AND event = 'stage_finished' AND result = 'finished') AS finished,
         (SELECT COUNT(*) FROM events WHERE day >= ?1 AND event = 'rally_finished') AS rallies_finished,
         (SELECT MIN(day) FROM events) AS since,
         (SELECT MAX(day) FROM events) AS last_day`, since),
    q(`SELECT day, SUM(event = 'stage_started') AS started, SUM(event = 'stage_finished' AND result = 'finished') AS finished
         FROM events WHERE day >= ? GROUP BY day ORDER BY day`, since),
    q(`SELECT rally, stage,
         SUM(event = 'stage_started') AS runs, COUNT(DISTINCT session) AS sessions,
         SUM(event = 'stage_finished' AND result = 'finished') AS finished,
         SUM(event = 'stage_finished' AND result = 'failed') AS failed,
         SUM(event = 'stage_finished' AND result = 'quit') AS quit,
         AVG(CASE WHEN event = 'stage_finished' THEN resets END) AS resets
         FROM events WHERE day >= ? AND event IN ('stage_started', 'stage_finished')
         GROUP BY rally, stage ORDER BY runs DESC LIMIT 200`, since),
    q(`SELECT rally, stage, time_s FROM events WHERE day >= ? AND event = 'stage_finished' AND result = 'finished'
         AND time_s IS NOT NULL LIMIT 50000`, since),
    q(`SELECT rally, MAX(stages_total) AS stages, SUM(event = 'rally_started') AS started,
         SUM(event = 'rally_finished') AS finished, COUNT(DISTINCT session) AS sessions
         FROM events WHERE day >= ? AND event IN ('rally_started', 'rally_finished') GROUP BY rally ORDER BY started DESC`, since),
    q(`SELECT mod AS v, COUNT(DISTINCT session) AS n FROM events WHERE day >= ? GROUP BY mod ORDER BY n DESC`, since),
    q(`SELECT game AS v, COUNT(DISTINCT session) AS n FROM events WHERE day >= ? GROUP BY game ORDER BY n DESC`, since),
    q(`SELECT earth AS v, COUNT(DISTINCT session) AS n FROM events WHERE day >= ? GROUP BY earth ORDER BY n DESC`, since),
    // (message: the newest one the group has, its row id padded in front so MAX picks it, then cut off)
    q(`SELECT code, module, mod, COUNT(*) AS times, COUNT(DISTINCT session) AS sessions, MAX(day) AS last,
         substr(MAX(printf('%012d', id) || message), 13) AS message
         FROM events WHERE event = 'error' AND day >= ? GROUP BY code, module, mod ORDER BY sessions DESC LIMIT 100`, since),
    q(`SELECT code, module, mod, MIN(day) AS first FROM events WHERE event = 'error' GROUP BY code, module, mod`),
    q(`SELECT cls AS v, COUNT(*) AS n FROM events WHERE day >= ? AND event = 'stage_finished' GROUP BY cls ORDER BY n DESC`, since),
    q(`SELECT car AS v, COUNT(*) AS n FROM events WHERE day >= ? AND event = 'stage_finished' AND car IS NOT NULL
         GROUP BY car ORDER BY n DESC LIMIT 20`, since),
    // players: distinct install numbers (the installs table); all time = the 12 months kept
    q(`SELECT
         (SELECT COUNT(DISTINCT install) FROM installs) AS all_time,
         (SELECT COUNT(DISTINCT install) FROM installs WHERE day >= ?1) AS in_range,
         (SELECT COUNT(DISTINCT install) FROM installs WHERE day >= ?2) AS last7`, since, daysAgo(6)),
    q(`SELECT day, COUNT(*) AS players FROM installs WHERE day >= ? GROUP BY day ORDER BY day`, since),
  ])
  const byStage = {}
  for (const t of times.results) (byStage[t.rally + "\u0000" + t.stage] ||= []).push(t.time_s)
  const stageRows = stages.results.map(s => {
    const t = byStage[s.rally + "\u0000" + s.stage] || []
    return { ...s, median_s: median(t), best_s: t.length ? t.reduce((a, b) => (b < a ? b : a)) : null }
  })
  // first seen, ever: per code (any version) and per code, module and version
  const firstCode = {}, firstRow = {}
  for (const f of firsts.results) {
    if (!firstCode[f.code] || f.first < firstCode[f.code]) firstCode[f.code] = f.first
    firstRow[[f.code, f.module, f.mod].join("\u0000")] = f.first
  }
  const errorRows = errors.results.map(e => ({ ...e, first_code: firstCode[e.code],
    first_ever: firstRow[[e.code, e.module, e.mod].join("\u0000")] }))
  return json({
    days, since, totals: tot.results[0], daily: daily.results,
    stages: stageRows, rallies: rallies.results, versions: { mod: mods.results, game: games.results, earth: earths.results },
    errors: errorRows, cars: { cls: classes.results, top: cars.results },
    players: { ...players.results[0], daily: perDay.results },
  })
}

// Kept a year: older rows are added to the monthly totals and deleted.
async function prune(env) {
  const cut = daysAgo(KEEP_DAYS)
  await env.DB.batch([
    env.DB.prepare(`INSERT INTO archive (month, event, rally, stage, result, n)
      SELECT substr(day, 1, 7), event, rally, stage, result, COUNT(*) FROM events WHERE day < ?
      GROUP BY substr(day, 1, 7), event, rally, stage, result`).bind(cut),
    env.DB.prepare("DELETE FROM events WHERE day < ?").bind(cut),
    env.DB.prepare("DELETE FROM installs WHERE day < ?").bind(cut),
  ])
}

// The online board's admin calls (online/worker), made from here so the owner's browser holds only the dashboard key
// and never the board's ADMIN_TOKEN (a secret of this Worker too: BOARD_ADMIN_TOKEN). Over the service binding BOARD
// (wrangler.toml) when there is one, else the board's public address. Only these calls are passed on, and the body
// sent is made here, never the browser's. A target is built from the path's match and, for stats, the one query
// value it takes, checked here (days: a whole number 1..365); no other part of the browser's address goes on.
const BOARD_URL = "https://earth-rally-board.station68.workers.dev"
const boardDays = url => {
  const d = url.searchParams.get("days")
  if (d === null) return 30
  return /^\d{1,3}$/.test(d) && Number(d) >= 1 && Number(d) <= 365 ? Number(d) : null
}
const BOARD_CALLS = [
  ["GET", /^\/api\/board\/stats$/, (m, url) => { const d = boardDays(url); return d && "/v1/admin/stats?days=" + d }],
  ["GET", /^\/api\/board\/flagged$/, () => "/v1/admin/flagged"],
  ["GET", /^\/api\/board\/stages$/, () => "/v1/admin/stages"],
  ["GET", /^\/api\/board\/stages\/([0-9a-f]{1,32})\/runs$/, m => "/v1/admin/stages/" + m[1] + "/runs"],
  ["GET", /^\/api\/board\/runs\/(\d{1,12})$/, m => "/v1/admin/runs/" + m[1]],
  ["POST", /^\/api\/board\/runs\/(\d{1,12})\/(move|approve)$/, m => "/v1/admin/runs/" + m[1] + "/" + m[2]],
  ["POST", /^\/api\/board\/runs\/(\d{1,12})\/(hide|restore)$/, m => "/v1/admin/runs/" + m[1],
    m => ({ status: m[2] === "hide" ? "hidden" : "ok" })],
  ["POST", /^\/api\/board\/players\/([0-9a-f]{1,64})\/(ban|unban)$/, m => "/v1/admin/players/" + m[1],
    m => ({ banned: m[2] === "ban" })],
]
async function boardApi(req, url, env) {
  let call = null, m = null
  for (const c of BOARD_CALLS) if (c[0] === req.method && (m = c[1].exec(url.pathname))) { call = c; break }
  if (!call) return empty(404)
  const path = call[2](m, url)
  if (!path) return json({ error: "days is a whole number from 1 to 365" }, 400)
  if (!env.BOARD_ADMIN_TOKEN) return json({ error: "BOARD_ADMIN_TOKEN is not set on the stats Worker" }, 503)
  const init = { method: call[0], headers: { authorization: "Bearer admin:" + env.BOARD_ADMIN_TOKEN, "content-type": "application/json" } }
  if (call[0] === "POST") init.body = JSON.stringify(call[3] ? call[3](m) : {})
  const target = (env.BOARD ? "https://board" : (env.BOARD_URL || BOARD_URL)) + path
  let r
  try {
    r = await (env.BOARD ? env.BOARD.fetch(new Request(target, init)) : fetch(target, init))
  } catch {
    return json({ error: "the board could not be reached" }, 502)
  }
  // (the board's 401 means BOARD_ADMIN_TOKEN is wrong, not the dashboard key: never passed on as a 401, which would
  // make the page forget the key)
  const text = await r.text()
  const out = r.status === 401 ? JSON.stringify({ error: "the board refused BOARD_ADMIN_TOKEN" }) : text
  return new Response(out, { status: r.status === 401 ? 502 : r.status,
    headers: { "content-type": "application/json", "cache-control": "no-store" } })
}

function authorised(req, env) {
  const key = env.DASHBOARD_KEY
  const got = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "")
  if (!key || got.length !== key.length) return false
  let d = 0
  for (let i = 0; i < key.length; i++) d |= key.charCodeAt(i) ^ got.charCodeAt(i)
  return d === 0
}

export default {
  async fetch(req, env, ctx) {
    const url = new URL(req.url)
    if (req.method === "HEAD") {
      const r = await this.fetch(new Request(req.url, { method: "GET", headers: req.headers }), env, ctx)
      return new Response(null, { status: r.status, headers: r.headers })
    }
    try {
      if (req.method === "POST" && url.pathname === "/v1/events") return await postEvents(req, env)
      // (reports carry exact GPS and admin calls a key: HTTPS only)
      const plain = url.protocol === "http:" && !LOCAL.has(url.hostname)
      if (plain && (url.pathname === "/v1/report" || url.pathname.startsWith("/v1/admin/") || url.pathname.startsWith("/api/traffic/"))) {
        return json({ ok: false, error: "use https" }, 400)
      }
      if (req.method === "POST" && url.pathname === "/v1/report") return await postReport(req, env)
      if (url.pathname.startsWith("/v1/admin/")) return await adminReport(req, url, env)
      if (req.method === "GET" && url.pathname === "/api/traffic/summary") {
        if (!authorised(req, env)) return empty(401)
        return await trafficSummary(url, env)
      }
      if (req.method === "GET" && url.pathname === "/api/summary") {
        if (!authorised(req, env)) return empty(401)
        return await summary(url, env)
      }
      if (url.pathname.startsWith("/api/board/")) {
        if (!authorised(req, env)) return empty(401)
        return await boardApi(req, url, env)
      }
      const page = { "/dashboard": DASHBOARD_HTML, "/dashboard.js": DASHBOARD_JS, "/traffic": TRAFFIC_HTML, "/traffic.js": TRAFFIC_JS }
      if (req.method === "GET" && page[url.pathname] !== undefined) {
        // (the key is typed here: never over plain HTTP, which only event posts may still use)
        if (url.protocol === "http:" && !LOCAL.has(url.hostname)) {
          url.protocol = "https:"
          return Response.redirect(url.toString(), 301)
        }
        const js = url.pathname.endsWith(".js")
        return new Response(page[url.pathname], { headers: {
          "content-type": js ? "text/javascript; charset=utf-8" : "text/html; charset=utf-8",
          "cache-control": "no-store", "x-robots-tag": "noindex", "referrer-policy": "no-referrer",
          "x-frame-options": "DENY", "x-content-type-options": "nosniff",
          // (script from this Worker only, never inline: a player-made name that slipped past esc() still could not run)
          "content-security-policy": "default-src 'none'; script-src 'self'; style-src 'unsafe-inline'; " +
            "connect-src 'self' https://api.github.com; img-src 'self' data:; form-action 'none'; frame-ancestors 'none'; base-uri 'none'",
        } })
      }
      if (req.method === "GET" && url.pathname === "/") {
        return new Response(`Earth Rally anonymous stats. What is kept and why: ${PRIVACY}\n`, { headers: { "content-type": "text/plain" } })
      }
      return empty(404)
    } catch (err) {
      console.error(String(err && err.message || err))
      return empty(500)
    }
  },
  // (each on its own: one failing must not stop the other, the bundles' 90 days are a promise to players)
  async scheduled(_event, env) {
    const done = await Promise.allSettled([prune(env), pruneTraffic(env)])
    for (const d of done) if (d.status === "rejected") console.error("prune: " + String(d.reason && d.reason.message || d.reason))
  },
}
