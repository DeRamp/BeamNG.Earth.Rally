// See the real dashboard on made-up data, with nothing deployed:  node server/preview.mjs  then open
// http://localhost:8787/dashboard  (key: preview). The Worker runs as is; D1 is Node's SQLite (d1shim.mjs) filled
// with 90 days of fake sessions. Downloads are the real ones: the page reads them from GitHub itself. The Leaderboards
// tab talks to the online board's own Worker (online/worker), run here too over a made-up board.
import { createServer } from "node:http"
import { makeDb } from "./d1shim.mjs"

const PORT = Number(process.env.PORT) || 8787
const { db, D1 } = makeDb()
const env = { DB: D1, DASHBOARD_KEY: "preview", BOARD_ADMIN_TOKEN: "preview" }
globalThis.caches = { default: { match: async () => null, put: async () => {} } }
globalThis.fetch = async () => new Response(JSON.stringify([
  ["v1.6.2-alpha", 412], ["v1.6.1-alpha", 288], ["v1.6.0-alpha", 251], ["ara-2026-pack", 199], ["v1.5.0-alpha", 134],
].map(([tag_name, n]) => ({ tag_name, assets: [{ download_count: n }] }))))
const worker = (await import("./src/worker.js")).default

// ---- fake data
let seed = 7
const rnd = () => (seed = (seed * 9301 + 49297) % 233280) / 233280
const pick = a => a[Math.floor(rnd() * a.length)]
const hex = () => Array.from({ length: 32 }, () => Math.floor(rnd() * 16).toString(16)).join("")
const rallies = [
  { rally: "ARA Rally 2026: Oregon Trail", stages: ["SS1 Dalton", "SS2 Cold Springs", "SS3 Hilltop", "SS4 Pine Ridge"], mins: [6, 7, 5, 9] },
  { rally: "ARA Rally 2026: Sno*Drift", stages: ["SS1 Wildcat", "SS2 Lake Shore", "SS3 Ironwood"], mins: [8, 6, 7] },
  { rally: "Warden Test Rally", stages: ["SS1 Warden", "SS2 Mill Creek", "SS3 Ridge"], mins: [4, 3, 5] },
]
const ins = db.prepare(`INSERT INTO events (day, event, session, mod, game, earth, rally, stage, pass, result, time_s, resets,
  stages_done, stages_total, code, module, message, car, cls) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`)
const add = (e) => ins.run(e.day, e.event, e.session, e.mod, e.game, e.earth, e.rally ?? null, e.stage ?? null, e.pass ?? null,
  e.result ?? null, e.time_s ?? null, e.resets ?? null, e.stages_done ?? null, e.stages_total ?? null, e.code ?? null, e.module ?? null,
  e.message ?? null, e.car ?? null, e.cls ?? null)
const errs = [["notes_nil_pace", "pacenotes", "attempt to index a nil value (field 'pace')"],
  ["area_dl_timeout", "autoRecce", "area download timed out after 120 s"], ["menu_action_drive", "main", "no vehicle to drive"]]
const cars = ["Hirochi Sunburst", "Ibishu Covet", "Cherrier FCV", "Gavril D-Series", "ETK 800-Series", "Bruckell Bastion"]
for (let d = 89; d >= 0; d--) {
  const day = new Date(Date.now() - d * 86400000).toISOString().slice(0, 10)
  const wk = [0, 6].includes(new Date(day).getUTCDay()) ? 1.6 : 1
  const sessions = Math.round((8 + (90 - d) * 0.12 + rnd() * 6) * wk)
  for (let k = 0; k < sessions; k++) {
    const c = { day, session: hex(), mod: d > 40 ? pick(["1.6.1-alpha", "1.6.2-alpha"]) : pick(["1.6.2-alpha", "1.6.2-alpha", "1.7.0-alpha"]),
      game: rnd() < 0.9 ? "0.40.5.0" : "0.40.4.0", earth: rnd() < 0.8 ? "1.10" : "1.9" }
    add({ ...c, event: "session_start" })
    // (one of a pool of players: the install number, in installs, once a day)
    const who = "1".repeat(24) + String(Math.floor(rnd() * Math.min(400, 40 + (90 - d) * 4))).padStart(8, "0")
    db.prepare("INSERT OR IGNORE INTO installs (install, day, mod, game, earth) VALUES (?, ?, ?, ?, ?)").run(who, day, c.mod, c.game, c.earth)
    const own = rnd() < 0.2
    const r = own ? null : pick(rallies)
    const full = !own && rnd() < 0.3
    const n = own ? 1 + Math.floor(rnd() * 3) : full ? r.stages.length : 1 + Math.floor(rnd() * 2)
    if (full) add({ ...c, event: "rally_started", rally: r.rally, stages_total: r.stages.length })
    let done = 0
    for (let i = 0; i < n; i++) {
      const si = full ? i : Math.floor(rnd() * (own ? 1 : r.stages.length))
      const name = own ? ["custom", "custom"] : [r.rally, r.stages[si]]
      add({ ...c, event: "stage_started", rally: name[0], stage: name[1], pass: si + 1 })
      const x = rnd(), result = x < 0.72 ? "finished" : x < 0.86 ? "failed" : "quit"
      add({ ...c, event: "stage_finished", rally: name[0], stage: name[1], pass: si + 1, result, resets: Math.floor(rnd() * rnd() * 4),
        car: pick(cars), cls: rnd() < 0.7 ? "stock" : "open",
        time_s: result === "finished" ? Math.round(((own ? 5 : r.mins[si]) + rnd() * 2) * 60) : null })
      if (result === "finished") done++
      else if (full) break
    }
    if (full && done === r.stages.length) add({ ...c, event: "rally_finished", rally: r.rally, stages_done: done, stages_total: done })
    if (rnd() < 0.04) { const [code, module, message] = pick(errs.slice(0, d < 20 ? 3 : 2)); add({ ...c, event: "error", code, module, message }) }
  }
}

// ---- Earth Traffic's made-up data (/traffic)
{
  const regs = [["US-CA", 0.9, 0.05], ["US-UT", 0.7, 0.2], ["US-WA", 0.8, 0.1], ["DE-BY", 0.5, 0.3], ["GB-ENG", 0.6, 0.2],
    ["AU-NSW", 0.4, 0.3], ["US-TX", 0.3, 0.4], ["FR-IDF", 0, 0.1], ["JP-13", 0, 0], ["BR-SP", 0, 0.05]]
  const te = db.prepare(`INSERT INTO traffic_events (day, event, session, mod, game, earth, region, grade, minutes, code, module, message)
    VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)`)
  const ti = db.prepare("INSERT OR IGNORE INTO traffic_installs (install, day, mod) VALUES (?, ?, ?)")
  const installs = Array.from({ length: 160 }, hex)
  for (let d = 59; d >= 0; d--) {
    const day = new Date(Date.now() - d * 86400000).toISOString().slice(0, 10)
    const n = Math.round(10 + (60 - d) * 0.6 + rnd() * 8)
    for (let k = 0; k < n; k++) {
      const s = hex(), mod = d > 20 ? "0.9.3" : "1.0.0", reg = pick(regs.slice(0, 3 + Math.floor(rnd() * 7)))
      ti.run(pick(installs.slice(0, 40 + Math.floor((60 - d) * 2))), day, mod)
      te.run(day, "session_start", s, mod, "0.38.3", "1.10.1", null, null, null, null, null, null)
      const m = 5 + Math.floor(rnd() * 50), x = rnd()
      const grade = x < reg[1] ? "real" : x < reg[1] + reg[2] ? "nearby" : rnd() < 0.8 ? "model" : "none"
      te.run(day, "drive", s, mod, "0.38.3", "1.10.1", reg[0], grade, m, null, null, null)
      if (rnd() < 0.05) te.run(day, "error", s, mod, "0.38.3", "1.10.1", null, null, null, "micro_nil", "micro", "attempt to index local 'vf' (a nil value)")
    }
  }
  const tr = db.prepare("INSERT INTO traffic_reports (id, day, at, reporter, status, issue, mod, region, category) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)")
  ;[["lanes", "US-UT", 41], ["touched", "US-CA", 42], ["stutter", "DE-BY", null], ["popping", "US-WA", 44]].forEach((x, i) =>
    tr.run(hex(), new Date(Date.now() - i * 86400000).toISOString().slice(0, 10), Date.now() - i * 86400000, hex(),
      x[2] ? "issue" : "inbox", x[2], "1.0.0", x[1], x[0]))
}

// ---- the online board: its real Worker over its own SQLite stand-in, as the service binding BOARD
const { makeD1 } = await import("../online/worker/dev/d1.mjs")
const boardWorker = (await import("../online/worker/src/index.js")).default
const BD = makeD1()
const benv = { DB: BD, ADMIN_TOKEN: "preview" }
env.BOARD = { fetch: req => boardWorker.fetch(req, benv) }
{
  const run = (sql, ...a) => BD.prepare(sql).bind(...a).run()
  const names = ["ReRamp", "Maja R", "gravel_gus", "Kiwi Flyer", "TarmacTom", "Ole_P", "nina.drives", "Brakeless",
    "x_cheater_x", "DustDevil", "Speedy_K", "Sigrid <b>V</b>"]
  for (let i = 0; i < names.length; i++) {
    await run("INSERT INTO players (id, secret_hash, name, created_at, banned) VALUES (?, 'x', ?, ?, ?)",
      "f" + String(i).padStart(3, "0"), names[i], Date.now(), names[i] === "x_cheater_x" ? 1 : 0)
  }
  // (a name on the board with no run yet: the Board stats tab counts it)
  await run("INSERT INTO players (id, secret_hash, name, created_at, banned) VALUES ('f999', 'x', 'mudlark', ?, 0)", Date.now())
  const bcars = ["Sunburst 2.0 Rally", "Covet Rally", "Scintilla Rally", "Pessima GTZ", "Bolide Rally (mod)"]
  const now = Date.now()
  let sn = 0
  for (const r of rallies) for (let si = 0; si < r.stages.length; si++) {
    const id = (0xa000 + sn++).toString(16).padStart(16, "0")
    await run("INSERT INTO stages (id, name, rally, start_lat, start_lon, finish_lat, finish_lon, length_m, created_at) VALUES (?, ?, ?, 45, -120, 45.1, -120, ?, ?)",
      id, r.stages[si], r.rally, r.mins[si] * 1800, now - 3 * 86400000)
    const n = Math.floor(6 + rnd() * 16)
    for (let k = 0; k < n; k++) {
      const pid = "f" + String(Math.floor(rnd() * names.length)).padStart(3, "0")
      const board = rnd() < 0.6 ? "stock" : "open"
      const x = rnd(), status = x < 0.08 ? "flagged" : x < 0.14 ? "hidden" : "ok"
      const flags = status === "ok" ? null : pick(["record", "clock", "jump", "short,finish", "resets"])
      const ms = Math.round((r.mins[si] + rnd() * 2) * 60000)
      const tr = JSON.stringify(Array.from({ length: 40 }, (_, j) => [j * ms / 39, 45 + j * 0.1 / 39 + Math.sin(j / 4) * 0.004, -120 + Math.cos(j / 5) * 0.01]))
      await run("INSERT INTO runs (stage_id, board, player_id, car, time_ms, penalty_ms, trace, mod_version, submitted_at, wall_ratio, status, flags, resets) " +
        "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?)", id, board, pid, pick(bcars), ms, rnd() < 0.2 ? 10000 : 0, tr,
        // (spread over 60 days, more of late, for the Board stats tab; a reset now and then)
        pick(["1.8.0-alpha", "1.8.1-alpha", "1.9.4-alpha", "1.10.1-alpha"]), now - Math.floor(rnd() * rnd() * 60 * 86400000), 1 + rnd() * 0.05,
        status, flags, JSON.stringify(rnd() < 0.4 ? [Math.round(ms * rnd())] : []))
    }
    // each player's best per board, as the Worker keeps it
    await run("INSERT OR REPLACE INTO best (stage_id, board, player_id, run_id, time_ms) SELECT stage_id, board, player_id, id, MIN(time_ms) " +
      "FROM runs WHERE stage_id = ? AND status = 'ok' GROUP BY stage_id, board, player_id", id)
  }
  const some = await BD.prepare("SELECT id FROM runs WHERE status = 'ok' ORDER BY id LIMIT 2").bind().all()
  for (const r of some.results) await run("INSERT INTO reports (run_id, player_id, why, at) VALUES (?, 'f001', 'too quick for that car', ?)", r.id, now)
}

// ---- serve: the Worker as is, plus the key filled in on the preview's dashboard only
createServer(async (req, res) => {
  const chunks = []
  for await (const ch of req) chunks.push(ch)
  const body = chunks.length ? Buffer.concat(chunks) : undefined
  const r = await worker.fetch(new Request("http://localhost:" + PORT + req.url, { method: req.method, headers: req.headers, body }), env, { waitUntil() {} })
  let out = Buffer.from(await r.arrayBuffer())
  if (req.url.startsWith("/traffic.js")) out = Buffer.from("localStorage.setItem('earthRallyDashboardKey', 'preview');\n" + out.toString())
  if (req.url.startsWith("/dashboard.js")) {
    out = Buffer.from("localStorage.setItem('earthRallyDashboardKey', 'preview');\n" + out.toString() +
      // (?pick: the first stage on the Leaderboards tab opened, a Ban asked, and the page's widths put in its title,
      // for a check in a headless browser)
      "\nif (/pick/.test(location.search)) setTimeout(function () { var s = document.querySelector('#stageList .st'); if (s) s.click();" +
      " setTimeout(function () { var b = document.querySelector('#bStock [data-act=ban]'); if (b) b.click();" +
      " document.title = 'W=' + document.documentElement.scrollWidth + ' C=' + document.documentElement.clientWidth; }, 800); }, 1500);\n")
  }
  res.writeHead(r.status, Object.fromEntries(r.headers))
  res.end(out)
}).listen(PORT, () => console.log("preview: http://localhost:" + PORT + "/dashboard  and /traffic  (key: preview)"))
