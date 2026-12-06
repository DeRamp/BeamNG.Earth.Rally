// Earth Traffic (DeRamp/beamng-earth-traffic) on the stats server: its anonymous stats, its in-game bug reports, and
// the numbers for its dashboard page (traffic_dashboard.js). Earth Rally's tables and queries are not touched: traffic
// has its own (schema.sql, migrate-2026-12-04-traffic.sql).
//
//   POST /v1/events  { app: "traffic", events: [...] }   stats, from the traffic helper (worker.js sends them here)
//   POST /v1/report  { app: "traffic", id, reporter, text, ... , bundle }
//                                                         an in-game bug report -> a GitHub issue (or the inbox)
//   GET  /v1/admin/report/<id>                            the report's private bundle (gzip); REPORT_ADMIN_KEY
//   GET  /v1/admin/inbox                                  reports held back (REPORT_MODE inbox, the daily cap); same key
//   GET  /api/traffic/summary?days=30                     the dashboard's numbers; DASHBOARD_KEY
//
// The GitHub token (GITHUB_TOKEN, a fine-grained token for DeRamp/beamng-earth-traffic with Issues: read and write
// only) is a secret of this Worker: never in the mod or the helper. REPORT_MODE: "github" (default), "inbox" (store
// only, no issues) or "off" (refuse reports).

export const TRAFFIC_REPO = "DeRamp/beamng-earth-traffic"
const MAX_EVENTS = 50
const MAX_PER_SESSION = 1000
export const MAX_REPORT = 1536 * 1024           // the whole report message (bundle base64 inside)
export const MAX_BUNDLE = 1024 * 1024           // the bundle itself, gzip bytes
export const PER_REPORTER_DAY = 3
export const GITHUB_WRITES_DAY = 40             // new issues and comments, all players together
export const PER_ADDRESS_DAY = 5                // one network address (players behind one router share it)
export const REPORTS_DAY = 300                  // every report stored in a day, inbox included (D1/R2 quota guard)
export const TESTER_DAY = 100                   // the maintainer's tests ("test": true, the helper's tester switch), per
                                                // reporter and per address, GitHub writes too (owner 2026-12-06)
const KEEP_BUNDLE_DAYS = 90
const KEEP_DAYS = 365
const HEX32 = /^[0-9a-f]{32}$/
const REGION = /^[A-Z]{2}(-[A-Z0-9]{1,3})?$/
const GRADES = new Set(["real", "nearby", "model", "none"])
export const CATEGORIES = { lanes: "Cars in the wrong lanes", popping: "Cars popping in or out", touched: "I hit a fake car",
  stutter: "Stutter or low FPS", crash: "Crash or error", other: "Something else" }

const text = (s, n = 80) => (typeof s === "string" || typeof s === "number") ? String(s).slice(0, n) : null
const today = () => new Date().toISOString().slice(0, 10)
const daysAgo = n => new Date(Date.now() - n * 86400000).toISOString().slice(0, 10)
const json = (body, status = 200) => new Response(JSON.stringify(body), {
  status, headers: { "content-type": "application/json", "cache-control": "no-store" } })
const empty = status => new Response(null, { status })

async function readJson(req, max) {
  const len = Number(req.headers.get("content-length") || 0)
  if (len > max) return null
  const raw = await req.text()
  if (raw.length > max) return null
  try { return JSON.parse(raw) } catch { return null }
}

// ---- stats

const EVENTS = { session_start: [], drive: ["region", "grade", "minutes"], error: ["code", "module", "message"], install_seen: [] }
const COLUMNS = ["day", "event", "session", "mod", "game", "earth", "region", "grade", "minutes", "code", "module", "message", "test"]

export function cleanTraffic(e) {
  if (!e || typeof e !== "object" || !EVENTS[e.event]) return null
  const install = e.event === "install_seen"
  if (install ? (typeof e.install !== "string" || !HEX32.test(e.install))
    : (typeof e.session !== "string" || !HEX32.test(e.session))) return null
  const day = typeof e.day === "string" && /^\d{4}-\d{2}-\d{2}$/.test(e.day) && e.day >= daysAgo(2) && e.day <= daysAgo(-2) ? e.day : today()
  const common = { day, event: e.event, mod: text(e.mod, 40), game: text(e.game, 40), earth: text(e.earth, 20) }
  if (install) return { ...common, install: e.install }
  const row = { ...common, session: e.session }
  if (e.event === "drive") {
    if (typeof e.region !== "string" || !REGION.test(e.region) || !GRADES.has(e.grade)) return null
    const m = Math.round(Number(e.minutes))
    if (!Number.isFinite(m) || m < 1 || m > 1440) return null
    Object.assign(row, { region: e.region, grade: e.grade, minutes: m })
  } else if (e.event === "error") {
    row.code = text(e.code); row.module = text(e.module); row.message = text(e.message, 200)
  }
  return row
}

export async function postTrafficEvents(body, env) {
  if (!Array.isArray(body.events) || body.events.length > MAX_EVENTS) return empty(400)
  // test: the maintainer's own PCs (the helper's tester switch), kept apart from players on the dashboard
  const test = body.test === true ? 1 : 0
  const rows = body.events.map(cleanTraffic).filter(Boolean).map(r => ({ ...r, test }))
  const sql = `INSERT INTO traffic_events (${COLUMNS.join(", ")}) VALUES (${COLUMNS.map(() => "?").join(", ")})`
  const installs = [], bySession = new Map(), inserts = []
  for (const r of rows) {
    if (r.event === "install_seen") installs.push(env.DB.prepare("INSERT OR IGNORE INTO traffic_installs (install, day, mod, game, earth, test) VALUES (?, ?, ?, ?, ?, ?)")
      .bind(r.install, r.day, r.mod ?? null, r.game ?? null, r.earth ?? null, r.test))
    else bySession.set(r.session, [...(bySession.get(r.session) || []), r])
  }
  for (const [session, mine] of bySession) {
    const { n } = await env.DB.prepare("SELECT COUNT(*) AS n FROM traffic_events WHERE session = ?").bind(session).first()
    if (n + mine.length > MAX_PER_SESSION) continue
    for (const r of mine) inserts.push(env.DB.prepare(sql).bind(...COLUMNS.map(c => r[c] ?? null)))
  }
  if (installs.length) await env.DB.batch(installs)
  if (inserts.length) await env.DB.batch(inserts)
  return empty(204)
}

// ---- reports

// Player text made safe for a public issue: no HTML, no links, no @mentions or #references that would ping people or
// tie issues together, no code fences that would break the page; at most 2,000 characters and 40 lines.
export function safeText(s, max = 2000) {
  let t = String(s ?? "").replace(/\r\n?/g, "\n").slice(0, max * 2)
  t = t.replace(/<\/?[A-Za-z!][^<>\n]*>/g, "")
    .replace(/</g, "‹")
    .replace(/!?\[([^\]]*)\]\([^)]*\)/g, "$1")
    .replace(/^\s*\[[^\]\n]*\]:.*$/gm, "")
    .replace(/(?:(?:\bhttps?:|\bftp:)?\/\/|\bwww\.)\S+/gi, "[link removed]")
    .replace(/@(?=[A-Za-z0-9_-])/g, "@​")
    .replace(/#(?=\d)/g, "#​")
    .replace(/\b(GH-)(?=\d)/gi, "$1​")
    .replace(/`{3,}/g, "'''")
    .replace(/[\u0000-\u0008\u000b-\u001f\u007f]/g, "")
  return t.split("\n").slice(0, 40).join("\n").slice(0, max).trim()
}
// a one-line field (map, car, version): plain, no markdown that matters, no new lines
export const field = (s, n = 80) => safeText(s, n).replace(/[|*_`<>]/g, "").replace(/\s+/g, " ").trim() || "?"

// The signature that makes two reports "the same error": the first error line with numbers, paths and quotes taken
// out. Only reports that carry an error line have one, and only those are joined into an open issue.
export async function signature(errors) {
  const first = (errors || []).find(e => typeof e === "string" && e.trim())
  if (!first) return null
  const norm = first.toLowerCase().replace(/0x[0-9a-f]+/g, "#").replace(/\d+(\.\d+)?/g, "#")
    .replace(/'[^']*'|"[^"]*"/g, "''").replace(/\s+/g, " ").trim().slice(0, 300)
  const h = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(norm))
  return [...new Uint8Array(h)].slice(0, 12).map(b => b.toString(16).padStart(2, "0")).join("")
}

function b64bytes(s) {
  if (typeof s !== "string" || s.length % 4 !== 0 || !/^[A-Za-z0-9+/]*={0,2}$/.test(s)) return null
  if (typeof Uint8Array.fromBase64 === "function") { try { return Uint8Array.fromBase64(s) } catch { return null } }
  let bin
  try { bin = atob(s) } catch { return null }
  const out = new Uint8Array(bin.length)
  for (let i = 0; i < bin.length; i++) out[i] = bin.charCodeAt(i)
  return out
}

// The report as checked here: every field the issue shows, cut to size.
export function cleanReport(b) {
  if (!b || typeof b !== "object") return null
  if (typeof b.id !== "string" || !HEX32.test(b.id) || typeof b.reporter !== "string" || !HEX32.test(b.reporter)) return null
  const t = safeText(b.text)
  if (t.length < 3) return null
  const s = b.situation && typeof b.situation === "object" ? b.situation : {}
  const num = (v, lo, hi) => { const n = Math.round(Number(v)); return Number.isFinite(n) && n >= lo && n <= hi ? n : null }
  return {
    id: b.id, reporter: b.reporter, text: t,
    category: CATEGORIES[b.category] ? b.category : "other",
    mod: field(b.mod, 40), game: field(b.game, 40), earth: field(b.earth, 20),
    map: field(b.map, 80), vehicle: field(b.vehicle, 80),
    region: typeof b.region === "string" && REGION.test(b.region) ? b.region : null,
    situation: { speed_kmh: num(s.speed_kmh, 0, 1000), fps: num(s.fps, 0, 1000), physics: num(s.physics, 0, 100),
      models: num(s.models, 0, 100000), tier: s.tier ? field(s.tier, 40) : null },
    errors: (Array.isArray(b.errors) ? b.errors : []).slice(0, 20).map(e => safeText(e, 300).replace(/\n/g, " ")).filter(Boolean),
    gps: b.gps === true, screenshot: b.screenshot === true, test: b.test === true,
  }
}

export function issueText(r, hasBundle) {
  const cat = CATEGORIES[r.category]
  const title = (r.test ? "[Test] " : "[In-game] ") + cat + ": " + r.text.split("\n")[0].replace(/^[>#\s-]+/, "").slice(0, 60)
  const sit = r.situation, parts = []
  if (sit.speed_kmh != null) parts.push(sit.speed_kmh + " km/h")
  if (sit.fps != null) parts.push(sit.fps + " FPS")
  if (sit.physics != null) parts.push(sit.physics + " physics cars")
  if (sit.models != null) parts.push(sit.models + " model cars")
  if (sit.tier) parts.push("tier " + sit.tier)
  const lines = [
    "### What went wrong", "", r.text.split("\n").map(l => "> " + l).join("\n"), "",
    "### Category", "", cat, "",
    "### Versions", "", `Mod ${r.mod} · BeamNG.drive ${r.game} · BeamNG.Earth ${r.earth}`, "",
    "### Where", "", `Map ${r.map} · region ${r.region || "unknown"} · car ${r.vehicle}` + (r.gps ? " · GPS attached (private bundle)" : ""), "",
    "### Situation", "", parts.length ? parts.join(" · ") : "not sent", "",
  ]
  if (r.errors.length) lines.push("### Errors", "", "```text", ...r.errors, "```", "")
  lines.push("### Reporter", "", r.test ? "The maintainer's test PC" : "In-game player (anonymous)", "",
    "### Report", "", `Report \`${r.id}\`` + (hasBundle ? ` · private bundle: logs${r.gps ? ", GPS" : ""}${r.screenshot ? ", screenshot" : ""}` : " · no bundle"),
    "", "<!-- hwtraffic-report:" + r.id + " -->")
  return { title: safeText(title, 120).replace(/\n/g, " "), body: lines.join("\n") }
}

async function github(env, method, path, body) {
  let r
  try {
    r = await fetch("https://api.github.com" + path, {
    method, body: body ? JSON.stringify(body) : undefined,
    headers: { authorization: "Bearer " + env.GITHUB_TOKEN, accept: "application/vnd.github+json",
      "user-agent": "earth-rally-stats", "x-github-api-version": "2022-11-28", "content-type": "application/json" },
    })
  } catch (e) {
    console.error("github unreachable: " + String(e && e.message || e))
    return { status: 0, data: null }
  }
  let data = null
  try { data = await r.json() } catch { /* no body */ }
  return { status: r.status, data }
}

export async function postReport(req, env) {
  const mode = env.REPORT_MODE || "github"
  if (mode === "off") return json({ ok: false, error: "reports are switched off for now" }, 503)
  const b = await readJson(req, MAX_REPORT)
  if (!b || b.app !== "traffic") return json({ ok: false, error: "not a report" }, 400)
  const r = cleanReport(b)
  if (!r) return json({ ok: false, error: "the report is missing its text or ids" }, 400)
  let bundle = null
  if (b.bundle != null) {
    bundle = b64bytes(b.bundle)
    if (!bundle || bundle.length > MAX_BUNDLE || bundle[0] !== 0x1f || bundle[1] !== 0x8b) return json({ ok: false, error: "bad bundle" }, 400)
  }
  const day = today()
  // Limits a script can't dodge with a fresh reporter id: per address (salted daily hash, the address itself is never
  // kept) and per day in all. The optional REPORT_LIMIT binding (wrangler.toml) also stops bursts from one address.
  const ip = req.headers.get("cf-connecting-ip") || ""
  if (env.REPORT_LIMIT && ip) {
    const { success } = await env.REPORT_LIMIT.limit({ key: ip })
    if (!success) return json({ ok: false, error: "too many reports at once, try again in a minute", later: true }, 429)
  }
  const ipHash = ip ? await hashHex(day + "|" + ip + "|" + (env.REPORT_ADMIN_KEY || "earth-traffic")) : null
  const sig = await signature(r.errors)
  const { title, body: text0 } = issueText(r, !!(bundle && env.BUNDLES))
  // Claim the id first: a resend (the helper retries after a timeout) or two copies at once find this row and do not
  // open a second issue. It starts 'pending' with the issue text kept, so one the Worker never finished stays visible
  // in the inbox. Limits count it at once, so reports that arrive together can't all slip under them.
  const claim = await env.DB.prepare(`INSERT INTO traffic_reports (id, day, at, reporter, ip, sig, status, issue, bundle,
    mod, region, category, body, test) VALUES (?, ?, ?, ?, ?, ?, 'pending', NULL, 0, ?, ?, ?, ?, ?) ON CONFLICT(id) DO NOTHING`)
    .bind(r.id, day, Date.now(), r.reporter, ipHash, sig, r.mod, r.region, r.category, JSON.stringify({ title, body: text0 }),
      r.test ? 1 : 0).run()
  if (!claim.meta || claim.meta.changes !== 1) {
    const seen = await env.DB.prepare("SELECT status, issue FROM traffic_reports WHERE id = ?").bind(r.id).first()
    return json({ ok: true, status: seen ? seen.status : "pending", issue: seen && seen.issue != null ? seen.issue : null, repeat: true })
  }
  const drop = () => env.DB.prepare("DELETE FROM traffic_reports WHERE id = ?").bind(r.id).run()
  const counts = await env.DB.prepare(`SELECT
      SUM(reporter = ?2 AND test = ?4) AS mine, SUM(ip IS NOT NULL AND ip = ?3 AND test = ?4) AS addr, SUM(test = ?4) AS everyone,
      SUM(test = ?4 AND status IN ('issue', 'comment', 'pending')) AS writes
    FROM traffic_reports WHERE day = ?1`).bind(day, r.reporter, ipHash, r.test ? 1 : 0).first()
  // (the daily caps are kept per pool: tests never use up the players' quota, and "test" can't dodge it either)
  // (a tester gets TESTER_DAY a day in the test pool; a player's quota is counted from the player pool alone)
  if (r.test ? (counts.mine > TESTER_DAY || counts.addr > TESTER_DAY)
    : (counts.mine > PER_REPORTER_DAY || counts.addr > PER_ADDRESS_DAY)) {
    await drop()
    return json({ ok: false, error: r.test ? "100 test reports a day: this one is kept and sent tomorrow"
      : "three reports a day: this one is kept and sent tomorrow", later: true }, 429)
  }
  if (counts.everyone > REPORTS_DAY) {
    await drop()
    return json({ ok: false, error: "too many reports today: this one is kept and sent tomorrow", later: true }, 429)
  }
  if (bundle && env.BUNDLES) await env.BUNDLES.put("traffic/" + r.id + ".json.gz", bundle, { httpMetadata: { contentType: "application/gzip" } })
  const hasBundle = !!(bundle && env.BUNDLES)
  const body = text0
  const done = (status, issue) => env.DB.prepare("UPDATE traffic_reports SET status = ?, issue = ?, bundle = ?, body = ? WHERE id = ?")
    .bind(status, issue, hasBundle ? 1 : 0, status === "inbox" ? JSON.stringify({ title, body }) : null, r.id).run()
  if (mode !== "github" || !env.GITHUB_TOKEN || counts.writes > (r.test ? TESTER_DAY : GITHUB_WRITES_DAY)) {
    await done("inbox", null)
    return json({ ok: true, status: "inbox" })
  }
  // the same error already has an open issue from the last 30 days: added there as a comment
  if (sig) {
    const prev = await env.DB.prepare(`SELECT issue FROM traffic_reports WHERE sig = ? AND day >= ? AND status IN ('issue', 'comment')
      AND issue IS NOT NULL AND test = ? ORDER BY at DESC LIMIT 1`).bind(sig, daysAgo(30), r.test ? 1 : 0).first()
    if (prev) {
      const st = await github(env, "GET", `/repos/${TRAFFIC_REPO}/issues/${prev.issue}`)
      if (st.status === 200 && st.data && st.data.state === "open") {
        const c = await github(env, "POST", `/repos/${TRAFFIC_REPO}/issues/${prev.issue}/comments`,
          { body: "**Seen again** (same error)\n\n" + body })
        if (c.status === 201) {
          await done("comment", prev.issue)
          return json({ ok: true, status: "comment", issue: prev.issue })
        }
      }
    }
  }
  // Player text, though the token makes the maintainer its author (in-game marks it as a player's). "Something else"
  // may be an idea, not a bug: it gets no type label, and triage decides between bug and suggestion.
  const labels = [...(r.category === "other" ? [] : ["bug"]), r.test ? "from-agent" : "from-player", "in-game", "needs-triage"]
  const made = await github(env, "POST", `/repos/${TRAFFIC_REPO}/issues`, { title, body, labels })
  if (made.status === 201 && made.data && made.data.number) {
    await done("issue", made.data.number)
    return json({ ok: true, status: "issue", issue: made.data.number })
  }
  console.error("github answered " + made.status)
  await done("inbox", null)
  return json({ ok: true, status: "inbox" })
}

async function hashHex(s) {
  const h = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s))
  return [...new Uint8Array(h)].slice(0, 16).map(b => b.toString(16).padStart(2, "0")).join("")
}

function adminOk(req, env) {
  const key = env.REPORT_ADMIN_KEY
  const got = (req.headers.get("authorization") || "").replace(/^Bearer\s+/i, "")
  if (!key || got.length !== key.length) return false
  let d = 0
  for (let i = 0; i < key.length; i++) d |= key.charCodeAt(i) ^ got.charCodeAt(i)
  return d === 0
}

export async function adminReport(req, url, env) {
  if (!adminOk(req, env)) return empty(401)
  if (url.pathname === "/v1/admin/inbox") {
    const { results } = await env.DB.prepare(`SELECT id, day, status, mod, region, category, test, body FROM traffic_reports
      WHERE status = 'inbox' OR (status = 'pending' AND at < ?) ORDER BY at LIMIT 200`).bind(Date.now() - 600000).all()
    return json({ inbox: results.map(x => ({ ...x, body: x.body ? JSON.parse(x.body) : null })) })
  }
  const m = /^\/v1\/admin\/report\/([0-9a-f]{32})$/.exec(url.pathname)
  if (!m) return empty(404)
  if (req.method === "POST") {
    // the inbox report turned into an issue by hand or by triage: { issue: N }
    const b = await readJson(req, 1024)
    const n = b && Number(b.issue)
    if (!Number.isInteger(n) || n < 1) return empty(400)
    await env.DB.prepare("UPDATE traffic_reports SET status = 'linked', issue = ?, body = NULL WHERE id = ? AND status IN ('inbox', 'pending')").bind(n, m[1]).run()
    return empty(204)
  }
  if (!env.BUNDLES) return json({ error: "no bundle store" }, 503)
  const o = await env.BUNDLES.get("traffic/" + m[1] + ".json.gz")
  if (!o) return empty(404)
  return new Response(o.body, { headers: { "content-type": "application/gzip", "cache-control": "no-store" } })
}

// ---- the dashboard's numbers

export async function trafficSummary(url, env) {
  const days = Math.min(Math.max(Number(url.searchParams.get("days")) || 30, 1), KEEP_DAYS)
  const since = daysAgo(days - 1)
  // the maintainer's tests (test = 1) are left out unless asked for: ?tests=1 shows only them
  const tests = url.searchParams.get("tests") === "1"
  const t = tests ? 1 : 0
  const q = (sql, ...b) => env.DB.prepare(sql).bind(...b)
  const [players, perDay, tot, regions, daily, mods, games, earths, errors, reports, reportDays] = await env.DB.batch([
    q(`SELECT
         (SELECT COUNT(DISTINCT install) FROM traffic_installs WHERE test = ?4) AS all_time,
         (SELECT COUNT(DISTINCT install) FROM traffic_installs WHERE day >= ?1 AND test = ?4) AS in_range,
         (SELECT COUNT(DISTINCT install) FROM traffic_installs WHERE day >= ?2 AND test = ?4) AS last7,
         (SELECT COUNT(DISTINCT install) FROM traffic_installs WHERE day = ?3 AND test = ?4) AS today`, since, daysAgo(6), today(), t),
    q("SELECT day, COUNT(*) AS players FROM traffic_installs WHERE day >= ? AND test = ? GROUP BY day ORDER BY day", since, t),
    q(`SELECT
         (SELECT COUNT(DISTINCT session) FROM traffic_events WHERE day >= ?1 AND test = ?2) AS sessions,
         (SELECT COALESCE(SUM(minutes), 0) FROM traffic_events WHERE day >= ?1 AND event = 'drive' AND test = ?2) AS minutes,
         (SELECT COUNT(DISTINCT region) FROM traffic_events WHERE day >= ?1 AND event = 'drive' AND test = ?2) AS regions,
         (SELECT MAX(day) FROM traffic_events WHERE test = ?2) AS last_day`, since, t),
    q(`SELECT region, SUM(minutes) AS minutes, COUNT(DISTINCT session) AS sessions,
         SUM(CASE WHEN grade = 'real' THEN minutes ELSE 0 END) AS real,
         SUM(CASE WHEN grade = 'nearby' THEN minutes ELSE 0 END) AS nearby,
         SUM(CASE WHEN grade = 'model' THEN minutes ELSE 0 END) AS model,
         SUM(CASE WHEN grade = 'none' THEN minutes ELSE 0 END) AS none
         FROM traffic_events WHERE day >= ? AND event = 'drive' AND test = ? GROUP BY region ORDER BY minutes DESC LIMIT 200`, since, t),
    q(`SELECT day, COUNT(DISTINCT session) AS sessions, SUM(CASE WHEN event = 'drive' THEN minutes ELSE 0 END) AS minutes
         FROM traffic_events WHERE day >= ? AND test = ? GROUP BY day ORDER BY day`, since, t),
    q("SELECT mod AS v, COUNT(DISTINCT session) AS n FROM traffic_events WHERE day >= ? AND test = ? GROUP BY mod ORDER BY n DESC", since, t),
    q("SELECT game AS v, COUNT(DISTINCT session) AS n FROM traffic_events WHERE day >= ? AND test = ? GROUP BY game ORDER BY n DESC", since, t),
    q("SELECT earth AS v, COUNT(DISTINCT session) AS n FROM traffic_events WHERE day >= ? AND test = ? GROUP BY earth ORDER BY n DESC", since, t),
    q(`SELECT code, module, mod, COUNT(*) AS times, COUNT(DISTINCT session) AS sessions, MAX(day) AS last,
         substr(MAX(printf('%012d', id) || message), 13) AS message
         FROM traffic_events WHERE event = 'error' AND day >= ? AND test = ? GROUP BY code, module, mod ORDER BY sessions DESC LIMIT 100`, since, t),
    q(`SELECT id, day, status, issue, mod, region, category FROM traffic_reports WHERE day >= ? AND test = ? ORDER BY at DESC LIMIT 100`, since, t),
    q(`SELECT day, COUNT(*) AS n, SUM(status = 'inbox') AS inbox FROM traffic_reports WHERE day >= ? AND test = ? GROUP BY day ORDER BY day`, since, t),
  ])
  return json({
    days, since, tests, repo: TRAFFIC_REPO, mode: env.REPORT_MODE || "github",
    players: { ...players.results[0], daily: perDay.results }, totals: tot.results[0],
    regions: regions.results, daily: daily.results,
    versions: { mod: mods.results, game: games.results, earth: earths.results },
    errors: errors.results, reports: reports.results, reportsDaily: reportDays.results,
  })
}

// Once a day (worker.js scheduled): a year of stats kept, bundles 90 days.
export async function pruneTraffic(env) {
  const cut = daysAgo(KEEP_DAYS)
  await env.DB.batch([
    env.DB.prepare("DELETE FROM traffic_events WHERE day < ?").bind(cut),
    env.DB.prepare("DELETE FROM traffic_installs WHERE day < ?").bind(cut),
    env.DB.prepare("DELETE FROM traffic_reports WHERE day < ?").bind(cut),
  ])
  if (!env.BUNDLES) return
  const old = Date.now() - KEEP_BUNDLE_DAYS * 86400000
  let cursor
  do {
    const page = await env.BUNDLES.list({ prefix: "traffic/", cursor })
    const gone = page.objects.filter(o => new Date(o.uploaded).getTime() < old).map(o => o.key)
    if (gone.length) await env.BUNDLES.delete(gone)
    cursor = page.truncated ? page.cursor : undefined
  } while (cursor)
}
