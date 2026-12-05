// Earth Rally online board: a Cloudflare Worker over a D1 database (schema.sql). The players' times only: the real
// results of a rally pack (the offline leaderboard) never come here. docs/research-online-leaderboards.md.
//
// API (JSON in and out; a player's calls carry `Authorization: Bearer <id>:<secret>`):
//   POST /v1/players               { name }                      -> { id, secret, name }
//   POST /v1/players/me            { name }                      -> { name }                (rename)
//   POST /v1/runs/start            { stage }                     -> { token, stageId }
//                                  (a first pass: { stage: { name, start, provisional: true } } -> { token, provisional })
//   POST /v1/runs                  { token, board, car, timeMs, penaltyMs, trace, resets, slowMs, modVersion,
//                                    stage (a first pass's token only: the stage as driven) }
//                                                                -> { runId, status, flags, best, pos, of }
//   POST /v1/boards                { stage, board, top, around, n } -> { stage, board, rows, of, you }
//   POST /v1/reports               { runId, why }                -> { ok }
//   POST /v1/admin/runs/:id        { status: ok | hidden | flagged } (Bearer admin:<ADMIN_TOKEN>)
//   POST /v1/admin/players/:id     { banned: true | false }      (Bearer admin:<ADMIN_TOKEN>)
//   GET  /v1/admin/flagged                                       -> { runs }
//   GET  /v1/admin/runs/:id                                      -> the run, its trace and its stage
//   GET  /v1/admin/stages                                        -> { stages } with run, flagged and reported counts
//   GET  /v1/admin/stages/:id/runs                               -> { stage, runs }: every run, both boards, any status
//   POST /v1/admin/runs/:id/move                                 the run to the other board (both boards worked out)
//   POST /v1/admin/runs/:id/approve                              status ok and its reports deleted
//   GET  /v1/admin/stats?days=N                                  -> the dashboard's Board stats tab in one (adminStats)
//   GET  /v1/health                                              -> { ok, version }
// A stage is described, never named by a key: { name, rally, start: [lat, lon], finish: [lat, lon], lengthM }.
// The server finds the stage within a tolerance (checks.stageDistance), so players whose lines differ by a few
// metres share a board. Boards: 'stock' (the game's own cars as they come) and 'open' (anything).

import { LIMITS, cleanName, cleanStage, cleanFirstPass, stageDistance, startBox, checkRun, hardFlags, metres } from "./checks.js"

const VERSION = "0.3.0"         // (not exported: workerd takes every export of the main module as a handler)
const BOARDS = new Set(["stock", "open"])
const RATE = { any: 60, submit: 6, register: 5 }          // per minute (register: per address)
const BODY_MAX = 1024 * 1024        // (a trace at its longest, 19000 points: about 700 KB)

class HttpError extends Error {
  constructor(status, message) { super(message); this.status = status }
}
const fail = (status, message) => { throw new HttpError(status, message) }

// (two players taking one name at once: the unique index answers for the second)
const nameTaken = e => {
  if (/UNIQUE/i.test(String(e && e.message))) fail(409, "that name is taken")
  throw e
}

const json = (body, status = 200) => new Response(JSON.stringify(body), {
  status, headers: { "content-type": "application/json; charset=utf-8", "cache-control": "no-store" },
})

async function sha256(s) {
  const d = await crypto.subtle.digest("SHA-256", new TextEncoder().encode(s))
  return [...new Uint8Array(d)].map(b => b.toString(16).padStart(2, "0")).join("")
}
function randomHex(bytes) {
  const a = new Uint8Array(bytes)
  crypto.getRandomValues(a)
  return [...a].map(b => b.toString(16).padStart(2, "0")).join("")
}
// Constant-time string compare (for the admin token).
function sameText(a, b) {
  if (typeof a !== "string" || typeof b !== "string" || a.length !== b.length) return false
  let x = 0
  for (let i = 0; i < a.length; i++) x |= a.charCodeAt(i) ^ b.charCodeAt(i)
  return x === 0
}

async function body(req) {
  const len = Number(req.headers.get("content-length") || 0)
  if (len > BODY_MAX) fail(413, "too large")
  const text = await req.text()
  if (text.length > BODY_MAX) fail(413, "too large")
  if (!text) return {}
  try {
    const v = JSON.parse(text)
    if (!v || typeof v !== "object" || Array.isArray(v)) fail(400, "a JSON object is needed")
    return v
  } catch (e) {
    if (e instanceof HttpError) throw e
    fail(400, "bad JSON")
  }
}

function bearer(req) {
  const h = req.headers.get("authorization") || ""
  const m = /^Bearer ([^:\s]+):(\S+)$/.exec(h)
  return m ? { id: m[1], secret: m[2] } : null
}

async function rateLimit(db, key, max, now, windowMs = 60000) {
  const win = Math.floor(now / windowMs)
  const row = await db.prepare(
    "INSERT INTO hits (key, win, n) VALUES (?, ?, 1) ON CONFLICT (key, win) DO UPDATE SET n = n + 1 RETURNING n",
  ).bind(key, win).first()
  if (row && row.n > max) fail(429, windowMs > 60000 ? "too many new stages today" : "too many requests: wait a minute")
  // (minute windows cleared now and then; a day's window is a small number, kept apart by its key)
  if (Math.random() < 0.02) {
    await db.prepare("DELETE FROM hits WHERE (win > 100000 AND win < ?) OR (win <= 100000 AND win < ?)")
      .bind(Math.floor(now / 60000) - 60, Math.floor(now / 86400000) - 2).run()
  }
}

// The player a call carries. limit: counted against RATE.any (board reads are not: each costs a D1 write).
async function player(env, req, now, limit = true) {
  const b = bearer(req)
  if (!b) fail(401, "no player")
  const p = await env.DB.prepare("SELECT id, name, secret_hash, banned FROM players WHERE id = ?").bind(b.id).first()
  if (!p || !sameText(p.secret_hash, await sha256(b.secret))) fail(401, "unknown player")
  if (p.banned) fail(403, "this player is banned")
  if (limit) await rateLimit(env.DB, "p:" + p.id, RATE.any, now)
  return p
}

function admin(env, req) {
  const b = bearer(req)
  if (!env.ADMIN_TOKEN || !b || b.id !== "admin" || !sameText(b.secret, env.ADMIN_TOKEN)) fail(401, "not an admin")
}

// The stage row a description matches (the nearest), or null.
async function findStage(db, st) {
  const [la0, la1, lo0, lo1] = startBox(st)
  const { results } = await db.prepare(
    "SELECT * FROM stages WHERE start_lat BETWEEN ? AND ? AND start_lon BETWEEN ? AND ?",
  ).bind(la0, la1, lo0, lo1).all()
  let best = null, bestD = Infinity
  for (const r of results || []) {
    const d = stageDistance(r, st)
    if (d !== null && d < bestD) { best = r; bestD = d }
  }
  return best
}

async function makeStage(db, st, now) {
  const id = randomHex(8)
  await db.prepare(
    "INSERT INTO stages (id, name, rally, start_lat, start_lon, finish_lat, finish_lon, length_m, created_at) " +
    "VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?)",
  ).bind(id, st.name, st.rally, st.start[0], st.start[1], st.finish[0], st.finish[1], st.lengthM, now).run()
  return db.prepare("SELECT * FROM stages WHERE id = ?").bind(id).first()
}

// Every best of a player worked out again (after a ban or unban: the board reads only players not banned, but the
// rows are kept right either way).
async function rebestPlayer(db, playerId) {
  const { results } = await db.prepare("SELECT DISTINCT stage_id, board FROM runs WHERE player_id = ?").bind(playerId).all()
  for (const r of results || []) await rebest(db, r.stage_id, r.board, playerId)
}

const stageOut = s => s && ({ id: s.id, name: s.name, rally: s.rally, lengthM: s.length_m })

// Each player's best ok run on a stage's board, worked out again (after a run is hidden or a player banned).
async function rebest(db, stageId, board, playerId) {
  const r = await db.prepare(
    "SELECT id, time_ms FROM runs WHERE stage_id = ? AND board = ? AND player_id = ? AND status = 'ok' " +
    "ORDER BY time_ms, id LIMIT 1",
  ).bind(stageId, board, playerId).first()
  if (r) {
    await db.prepare(
      "INSERT INTO best (stage_id, board, player_id, run_id, time_ms) VALUES (?, ?, ?, ?, ?) " +
      "ON CONFLICT (stage_id, board, player_id) DO UPDATE SET run_id = excluded.run_id, time_ms = excluded.time_ms",
    ).bind(stageId, board, playerId, r.id, r.time_ms).run()
  } else {
    await db.prepare("DELETE FROM best WHERE stage_id = ? AND board = ? AND player_id = ?")
      .bind(stageId, board, playerId).run()
  }
}

const LIVE = "FROM best b JOIN players p ON p.id = b.player_id JOIN runs r ON r.id = b.run_id " +
  "WHERE b.stage_id = ? AND b.board = ? AND p.banned = 0"

async function placeOf(db, stageId, board, timeMs) {
  const r = await db.prepare(`SELECT COUNT(*) AS n ${LIVE} AND b.time_ms < ?`).bind(stageId, board, timeMs).first()
  return (r ? r.n : 0) + 1
}

// A board: the top rows, and the rows either side of `around` (a player id) when it is placed below them. One
// ranked query (equal times share a place: RANK; the order among them: ROW_NUMBER).
async function boardOf(db, stage, board, top, around, n) {
  const ranked = "WITH ranked AS (SELECT b.time_ms AS timeMs, b.player_id AS pid, p.name AS name, r.car AS car, " +
    "r.id AS runId, RANK() OVER (ORDER BY b.time_ms) AS pos, ROW_NUMBER() OVER (ORDER BY b.time_ms, b.run_id) AS rn, " +
    `COUNT(*) OVER () AS total ${LIVE}) `
  const mine = around ? await db.prepare(`${ranked}SELECT rn FROM ranked WHERE pid = ?`)
    .bind(stage.id, board, around).first() : null
  const lo = mine ? Math.max(1, mine.rn - n) : 0, hi = mine ? mine.rn + n : -1
  const { results } = await db.prepare(`${ranked}SELECT * FROM ranked WHERE rn <= ? OR rn BETWEEN ? AND ? ORDER BY rn`)
    .bind(stage.id, board, top, lo, hi).all()
  const list = results || []
  const of = list.length ? list[0].total : 0
  const leader = list.length && list[0].rn === 1 ? list[0].timeMs : null
  const me = list.find(r => r.pid === around)
  let prev = 0
  return {
    stage: stageOut(stage), board, of,
    you: me ? { pos: me.pos, timeMs: me.timeMs, runId: me.runId } : null,
    rows: list.map(r => {
      const row = { pos: r.pos, name: r.name, car: r.car, timeMs: r.timeMs, gapMs: leader === null ? 0 : r.timeMs - leader,
        runId: r.runId, you: r.pid === around || undefined, skipped: r.rn > prev + 1 || undefined }
      prev = r.rn
      return row
    }),
  }
}

// The Board stats tab of the owner's dashboard: totals, players, stages, cars and when runs come in, from the board's
// own tables. Hidden runs and banned players are left out of everything (flagged runs count: they are kept, only
// held back). Totals and tables are all time; daily, mod versions and the run times (for the time of day, bucketed
// by the browser in its own time zone) cover the last `days` UTC days. Every list is capped.
const DAY_MS = 86400000
async function adminStats(db, days, now) {
  const since = (Math.floor(now / DAY_MS) - (days - 1)) * DAY_MS, week = now - 7 * DAY_MS
  // (the columns needed only: never the trace)
  const LIVE_RUNS = "WITH live AS (SELECT r.id, r.stage_id, r.board, r.player_id, r.car, r.time_ms, r.mod_version, " +
    "r.submitted_at, r.status, r.resets FROM runs r JOIN players p ON p.id = r.player_id " +
    "WHERE p.banned = 0 AND r.status != 'hidden') "
  // (each player's place on each board: their best, ranked; only ok runs of players not banned)
  const PLACES = "WITH placed AS (SELECT b.player_id, b.stage_id, b.board, " +
    "RANK() OVER (PARTITION BY b.stage_id, b.board ORDER BY b.time_ms) AS pos " +
    "FROM best b JOIN players p ON p.id = b.player_id JOIN runs r ON r.id = b.run_id " +
    "WHERE p.banned = 0 AND r.status = 'ok') "
  const all = (sql, ...a) => db.prepare(sql).bind(...a).all().then(x => x.results || [])
  const [tot, reg, daily, firsts, players, stages, rallies, cars, mods, times] = await Promise.all([
    db.prepare(LIVE_RUNS + "SELECT COUNT(*) AS runs, COUNT(DISTINCT l.player_id) AS drivers, " +
      "COUNT(DISTINCT l.stage_id) AS stages, COUNT(DISTINCT s.rally) AS rallies, " +
      "COALESCE(SUM(s.length_m), 0) AS lengthM, COALESCE(SUM(l.time_ms), 0) AS timeMs, " +
      "COALESCE(SUM(l.board = 'stock'), 0) AS stock, COALESCE(SUM(l.board = 'open'), 0) AS open, " +
      "COALESCE(SUM(l.status = 'flagged'), 0) AS flagged, " +
      "AVG(CASE WHEN json_valid(l.resets) AND json_type(l.resets) = 'array' THEN json_array_length(l.resets) ELSE 0 END) AS resets, " +
      "COUNT(DISTINCT CASE WHEN l.submitted_at >= ? THEN l.player_id END) AS active7, " +
      "(SELECT COUNT(*) FROM (SELECT player_id FROM live GROUP BY player_id HAVING MIN(submitted_at) >= ?)) AS new7 " +
      "FROM live l JOIN stages s ON s.id = l.stage_id").bind(week, week).first(),
    db.prepare("SELECT COUNT(*) AS n FROM players WHERE banned = 0").first(),
    all(LIVE_RUNS + "SELECT date(submitted_at / 1000, 'unixepoch') AS day, COUNT(*) AS runs, " +
      "COUNT(DISTINCT player_id) AS players FROM live WHERE submitted_at >= ? GROUP BY day ORDER BY day LIMIT 400", since),
    all(LIVE_RUNS + "SELECT day, COUNT(*) AS n FROM (SELECT date(MIN(submitted_at) / 1000, 'unixepoch') AS day " +
      "FROM live GROUP BY player_id) GROUP BY day ORDER BY day LIMIT 2000"),
    all(LIVE_RUNS + ", " + PLACES.slice(5) + ", places AS (SELECT player_id, SUM(pos = 1) AS records, SUM(pos <= 3) AS podiums " +
      "FROM placed GROUP BY player_id), mine AS (SELECT player_id, COUNT(*) AS runs, COUNT(DISTINCT stage_id) AS stages, " +
      "MAX(submitted_at) AS lastAt FROM live GROUP BY player_id) " +
      "SELECT p.name, COALESCE(m.runs, 0) AS runs, COALESCE(m.stages, 0) AS stages, m.lastAt, " +
      "COALESCE(x.records, 0) AS records, COALESCE(x.podiums, 0) AS podiums " +
      "FROM players p LEFT JOIN mine m ON m.player_id = p.id LEFT JOIN places x ON x.player_id = p.id WHERE p.banned = 0 " +
      "ORDER BY runs DESC, m.lastAt DESC, p.name LIMIT 100"),
    all(LIVE_RUNS + "SELECT s.name, s.rally, s.length_m AS lengthM, COUNT(*) AS runs, COUNT(DISTINCT l.player_id) AS players, " +
      "(SELECT MIN(b.time_ms) FROM best b JOIN players p ON p.id = b.player_id JOIN runs r ON r.id = b.run_id " +
      "WHERE b.stage_id = s.id AND b.board = 'stock' AND p.banned = 0 AND r.status = 'ok') AS recordMs " +
      "FROM live l JOIN stages s ON s.id = l.stage_id GROUP BY s.id ORDER BY runs DESC, s.name LIMIT 200"),
    all(LIVE_RUNS + "SELECT s.rally, COUNT(*) AS runs FROM live l JOIN stages s ON s.id = l.stage_id " +
      "GROUP BY s.rally ORDER BY runs DESC LIMIT 50"),
    all(LIVE_RUNS + "SELECT car, COUNT(*) AS runs FROM live WHERE car IS NOT NULL GROUP BY car ORDER BY runs DESC LIMIT 10"),
    all(LIVE_RUNS + "SELECT mod_version AS v, COUNT(*) AS runs FROM live WHERE submitted_at >= ? " +
      "GROUP BY mod_version ORDER BY runs DESC LIMIT 20", since),
    all(LIVE_RUNS + "SELECT submitted_at AS at FROM live WHERE submitted_at >= ? ORDER BY submitted_at DESC LIMIT 20000", since),
  ])
  let sum = 0
  return {
    days, since: new Date(since).toISOString().slice(0, 10),
    totals: { players: reg ? reg.n : 0, drivers: tot.drivers, active7: tot.active7, new7: tot.new7, runs: tot.runs,
      stages: tot.stages, rallies: tot.rallies, km: tot.lengthM / 1000, timeMs: tot.timeMs, stock: tot.stock,
      open: tot.open, flagged: tot.flagged, resetsPerRun: tot.runs ? tot.resets : null },
    daily, growth: firsts.map(f => ({ day: f.day, players: (sum += f.n) })),
    players, stages: stages.map(s => ({ ...s,
      recordKmh: s.recordMs && s.lengthM ? s.lengthM / s.recordMs * 3600 : null })),
    rallies, cars, mods, times: times.map(t => t.at),
  }
}

async function route(req, env) {
  const url = new URL(req.url)
  const path = url.pathname.replace(/\/+$/, "")
  const now = Date.now()
  const db = env.DB
  const ip = req.headers.get("cf-connecting-ip") || "local"

  if (req.method === "GET" && path === "/v1/health") return json({ ok: true, version: VERSION })

  if (req.method === "POST" && path === "/v1/players") {
    await rateLimit(db, "ip:" + ip, RATE.register, now)
    const b = await body(req)
    const n = cleanName(b.name)
    if (n.error) fail(400, n.error)
    const taken = await db.prepare("SELECT 1 FROM players WHERE name = ? COLLATE NOCASE").bind(n.name).first()
    if (taken) fail(409, "that name is taken")
    const id = randomHex(12), secret = randomHex(24)
    await db.prepare("INSERT INTO players (id, secret_hash, name, created_at) VALUES (?, ?, ?, ?)")
      .bind(id, await sha256(secret), n.name, now).run().catch(nameTaken)
    return json({ id, secret, name: n.name })
  }

  if (req.method === "POST" && path === "/v1/players/me") {
    const p = await player(env, req, now)
    const n = cleanName((await body(req)).name)
    if (n.error) fail(400, n.error)
    const taken = await db.prepare("SELECT id FROM players WHERE name = ? COLLATE NOCASE").bind(n.name).first()
    if (taken && taken.id !== p.id) fail(409, "that name is taken")
    await db.prepare("UPDATE players SET name = ? WHERE id = ?").bind(n.name, p.id).run().catch(nameTaken)
    return json({ name: n.name })
  }

  if (req.method === "POST" && path === "/v1/runs/start") {
    const p = await player(env, req, now)
    const raw = (await body(req)).stage
    // (a first pass: the stage is found, or made, when the run is sent with its whole line; the token keeps where
    // it starts, "near:lat,lon", in place of a stage id)
    if (raw && raw.provisional === true) {
      const f = cleanFirstPass(raw)
      if (f.error) fail(400, f.error)
      const token = randomHex(16)
      await db.prepare("INSERT INTO tokens (token, player_id, stage_id, issued_at) VALUES (?, ?, ?, ?)")
        .bind(token, p.id, `near:${f.near[0]},${f.near[1]}`, now).run()
      return json({ token, stageId: null, provisional: true })
    }
    const s = cleanStage(raw)
    if (s.error) fail(400, s.error)
    let stage = await findStage(db, s.stage)
    if (!stage) {
      await rateLimit(db, "st:" + p.id, LIMITS.STAGES_PER_DAY, now, 24 * 3600 * 1000)
      stage = await makeStage(db, s.stage, now)
    }
    const token = randomHex(16)
    await db.prepare("INSERT INTO tokens (token, player_id, stage_id, issued_at) VALUES (?, ?, ?, ?)")
      .bind(token, p.id, stage.id, now).run()
    return json({ token, stageId: stage.id })
  }

  if (req.method === "POST" && path === "/v1/runs") {
    const p = await player(env, req, now)
    await rateLimit(db, "s:" + p.id, RATE.submit, now)
    const b = await body(req)
    if (!BOARDS.has(b.board)) fail(400, "board is stock or open")
    const t = typeof b.token === "string" &&
      await db.prepare("SELECT * FROM tokens WHERE token = ?").bind(b.token).first()
    if (!t || t.player_id !== p.id) fail(400, "unknown run token")
    if (t.used) fail(409, "this run was sent already")
    if (now - t.issued_at > LIMITS.TOKEN_MAX_AGE_MS) fail(400, "the run token is too old")
    // (a first pass's token: the run brings its stage, which must start near where the token was asked for)
    let firstPass = null
    if (String(t.stage_id).startsWith("near:")) {
      const s = cleanStage(b.stage)
      if (s.error) fail(400, s.error)
      const [nLat, nLon] = String(t.stage_id).slice(5).split(",").map(Number)
      if (!(metres(nLat, nLon, s.stage.start[0], s.stage.start[1]) <= LIMITS.FIRST_PASS_NEAR_M)) {
        fail(400, "the stage does not start where the run did")
      }
      firstPass = { desc: s.stage, row: await findStage(db, s.stage) }
      // (the day's new-stage limit, here at the submission: 403, not 429, which the companion would queue and retry
      // all day, holding back the runs behind it)
      if (!firstPass.row) {
        await rateLimit(db, "st:" + p.id, LIMITS.STAGES_PER_DAY, now, 24 * 3600 * 1000).catch(e => {
          if (e instanceof HttpError && e.status === 429) fail(403, e.message)
          throw e
        })
      }
    }
    // (used before anything else can fail, so a run is never counted twice)
    const claim = await db.prepare("UPDATE tokens SET used = 1 WHERE token = ? AND used = 0").bind(b.token).run()
    if (claim.meta && claim.meta.changes === 0) fail(409, "this run was sent already")
    // (a failure of our own from here -- D1 down -- gives the token back, so the companion's retry is taken; a run
    // the checks refuse keeps it used)
    let inserted = false
    try {
      const stage = firstPass ? (firstPass.row || await makeStage(db, firstPass.desc, now))
        : await db.prepare("SELECT * FROM stages WHERE id = ?").bind(t.stage_id).first()
      if (!stage) fail(400, "unknown stage")
      const run = { timeMs: b.timeMs, penaltyMs: b.penaltyMs ?? 0, trace: b.trace, resets: b.resets, slowMs: b.slowMs,
        board: b.board }
      const c = checkRun(run, stage, now - t.issued_at)
      if (c.reject) fail(422, c.reject)
      const flags = [...c.flags]
      // (a time well ahead of the board's best, on a board with a few times: looked at before it shows)
      const rec = await db.prepare(`SELECT MIN(b.time_ms) AS t, COUNT(*) AS n ${LIVE}`).bind(stage.id, b.board).first()
      if (rec && rec.n >= LIMITS.RECORD_MIN_TIMES && rec.t && run.timeMs < rec.t * (1 - LIMITS.RECORD_SHARE)) flags.push("record")
      const status = hardFlags(flags).length ? "flagged" : "ok"
      const car = typeof b.car === "string" ? b.car.slice(0, LIMITS.TEXT_MAX) : null
      const ver = typeof b.modVersion === "string" ? b.modVersion.slice(0, 32) : null
      const ins = await db.prepare(
        "INSERT INTO runs (stage_id, board, player_id, car, time_ms, penalty_ms, trace, mod_version, submitted_at, " +
        "wall_ratio, status, flags, resets, slow_ms) VALUES (?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?, ?) RETURNING id",
      ).bind(stage.id, b.board, p.id, car, run.timeMs, run.penaltyMs, JSON.stringify(run.trace), ver, now,
        c.wallRatio, status, flags.join(",") || null, JSON.stringify(c.resets || []),
        Number.isFinite(run.slowMs) ? Math.round(run.slowMs) : null).first()
      inserted = true
      if (status === "ok") await rebest(db, stage.id, b.board, p.id)
      const mine = await db.prepare("SELECT time_ms FROM best WHERE stage_id = ? AND board = ? AND player_id = ?")
        .bind(stage.id, b.board, p.id).first()
      const of = await db.prepare(`SELECT COUNT(*) AS n ${LIVE}`).bind(stage.id, b.board).first()
      return json({
        runId: ins.id, status, flags, stage: stageOut(stage), board: b.board,
        best: mine ? mine.time_ms : null, pos: mine ? await placeOf(db, stage.id, b.board, mine.time_ms) : null,
        of: of ? of.n : 0,
      })
    } catch (e) {
      if (!(e instanceof HttpError) && !inserted) {     // (once the run is in, a retry would store it twice)
        await db.prepare("UPDATE tokens SET used = 0 WHERE token = ?").bind(b.token).run().catch(() => {})
      }
      throw e
    }
  }

  if (req.method === "POST" && path === "/v1/boards") {
    const b = await body(req)
    // (bad credentials -- a player this board no longer knows -- read the board as anyone does)
    const p = bearer(req) ? await player(env, req, now, false).catch(e => {
      if (e instanceof HttpError && e.status === 401) return null
      throw e
    }) : null
    await rateLimit(db, (p ? "b:" + p.id : "ip:" + ip), RATE.any, now)
    const s = cleanStage(b.stage)
    if (s.error) fail(400, s.error)
    const board = BOARDS.has(b.board) ? b.board : "stock"
    const top = Math.max(1, Math.min(50, Number.isInteger(b.top) ? b.top : 10))
    const n = Math.max(0, Math.min(5, Number.isInteger(b.n) ? b.n : 2))
    const stage = await findStage(db, s.stage)
    if (!stage) return json({ stage: null, board, of: 0, rows: [], you: null })
    return json(await boardOf(db, stage, board, top, p ? p.id : null, n))
  }

  if (req.method === "POST" && path === "/v1/reports") {
    const p = await player(env, req, now)
    const b = await body(req)
    if (!Number.isInteger(b.runId)) fail(400, "runId is needed")
    const r = await db.prepare("SELECT id FROM runs WHERE id = ?").bind(b.runId).first()
    if (!r) fail(404, "no such run")
    const why = typeof b.why === "string" ? b.why.slice(0, 200) : null
    await db.prepare("INSERT OR IGNORE INTO reports (run_id, player_id, why, at) VALUES (?, ?, ?, ?)")
      .bind(b.runId, p.id, why, now).run()
    return json({ ok: true })
  }

  let m
  if (req.method === "POST" && (m = /^\/v1\/admin\/runs\/(\d+)$/.exec(path))) {
    admin(env, req)
    const status = (await body(req)).status
    if (!["ok", "hidden", "flagged"].includes(status)) fail(400, "status is ok, hidden or flagged")
    const r = await db.prepare("SELECT * FROM runs WHERE id = ?").bind(Number(m[1])).first()
    if (!r) fail(404, "no such run")
    await db.prepare("UPDATE runs SET status = ? WHERE id = ?").bind(status, r.id).run()
    await rebest(db, r.stage_id, r.board, r.player_id)
    return json({ ok: true, runId: r.id, status })
  }
  if (req.method === "POST" && (m = /^\/v1\/admin\/players\/([0-9a-f]+)$/.exec(path))) {
    admin(env, req)
    const banned = (await body(req)).banned === true ? 1 : 0
    const r = await db.prepare("UPDATE players SET banned = ? WHERE id = ?").bind(banned, m[1]).run()
    if (r.meta && r.meta.changes === 0) fail(404, "no such player")
    await rebestPlayer(db, m[1])
    return json({ ok: true, banned: banned === 1 })
  }
  if (req.method === "POST" && (m = /^\/v1\/admin\/runs\/(\d+)\/(move|approve)$/.exec(path))) {
    admin(env, req)
    const r = await db.prepare("SELECT * FROM runs WHERE id = ?").bind(Number(m[1])).first()
    if (!r) fail(404, "no such run")
    if (m[2] === "move") {
      const to = r.board === "stock" ? "open" : "stock"
      await db.prepare("UPDATE runs SET board = ? WHERE id = ?").bind(to, r.id).run()
      await rebest(db, r.stage_id, r.board, r.player_id)
      await rebest(db, r.stage_id, to, r.player_id)
      return json({ ok: true, runId: r.id, board: to })
    }
    await db.prepare("UPDATE runs SET status = 'ok' WHERE id = ?").bind(r.id).run()
    await db.prepare("DELETE FROM reports WHERE run_id = ?").bind(r.id).run()
    await rebest(db, r.stage_id, r.board, r.player_id)
    return json({ ok: true, runId: r.id, status: "ok" })
  }
  if (req.method === "GET" && path === "/v1/admin/stages") {
    admin(env, req)
    const { results } = await db.prepare(
      "SELECT s.id, s.name, s.rally, s.length_m AS lengthM, s.created_at AS createdAt, " +
      "COUNT(r.id) AS runs, COALESCE(SUM(r.status = 'flagged'), 0) AS flagged, " +
      "COALESCE(SUM(r.status = 'ok' AND EXISTS (SELECT 1 FROM reports x WHERE x.run_id = r.id)), 0) AS reported " +
      "FROM stages s LEFT JOIN runs r ON r.stage_id = s.id GROUP BY s.id ORDER BY s.rally, s.name LIMIT 2000",
    ).all()
    return json({ stages: results || [] })
  }
  if (req.method === "GET" && (m = /^\/v1\/admin\/stages\/([0-9a-f]+)\/runs$/.exec(path))) {
    admin(env, req)
    const st = await db.prepare("SELECT * FROM stages WHERE id = ?").bind(m[1]).first()
    if (!st) fail(404, "no such stage")
    const { results } = await db.prepare(
      "SELECT r.id, r.board, r.player_id AS playerId, p.name AS player, p.banned, r.car, r.time_ms AS timeMs, " +
      "r.penalty_ms AS penaltyMs, r.submitted_at AS at, r.mod_version AS modVersion, r.status, r.flags, " +
      "r.wall_ratio AS wallRatio, (b.run_id IS NOT NULL) AS isBest, " +
      "(SELECT COUNT(*) FROM reports x WHERE x.run_id = r.id) AS reports, " +
      "(SELECT group_concat(x.why, ' | ') FROM reports x WHERE x.run_id = r.id) AS reasons " +
      "FROM runs r JOIN players p ON p.id = r.player_id " +
      "LEFT JOIN best b ON b.run_id = r.id AND b.stage_id = r.stage_id AND b.board = r.board AND b.player_id = r.player_id " +
      "WHERE r.stage_id = ? ORDER BY r.board, r.time_ms, r.id LIMIT 5000",
    ).bind(st.id).all()
    return json({ stage: { ...stageOut(st), createdAt: st.created_at }, runs: (results || []).map(r => ({
      ...r, banned: !!r.banned, isBest: !!r.isBest })) })
  }
  if (req.method === "GET" && (m = /^\/v1\/admin\/runs\/(\d+)$/.exec(path))) {
    admin(env, req)
    const r = await db.prepare(
      "SELECT r.*, p.name AS player, s.name AS stage, s.rally, s.start_lat, s.start_lon, s.finish_lat, s.finish_lon, " +
      "s.length_m FROM runs r JOIN players p ON p.id = r.player_id JOIN stages s ON s.id = r.stage_id WHERE r.id = ?",
    ).bind(Number(m[1])).first()
    if (!r) fail(404, "no such run")
    return json({ ...r, trace: JSON.parse(r.trace || "[]"), resets: JSON.parse(r.resets || "[]") })
  }
  if (req.method === "GET" && path === "/v1/admin/stats") {
    admin(env, req)
    const d = url.searchParams.get("days")
    const days = d === null ? 30 : /^\d{1,3}$/.test(d) ? Number(d) : 0
    if (days < 1 || days > 365) fail(400, "days is a whole number from 1 to 365")
    return json(await adminStats(db, days, now))
  }
  if (req.method === "GET" && path === "/v1/admin/flagged") {
    admin(env, req)
    const { results } = await db.prepare(
      "SELECT r.id, r.stage_id AS stageId, s.name AS stage, r.board, p.name AS player, r.player_id AS playerId, " +
      "r.car, r.time_ms AS timeMs, r.flags, r.wall_ratio AS wallRatio, r.submitted_at AS at, " +
      "(SELECT COUNT(*) FROM reports x WHERE x.run_id = r.id) AS reports " +
      "FROM runs r JOIN players p ON p.id = r.player_id JOIN stages s ON s.id = r.stage_id " +
      // (a hidden run keeps its reports, but is dealt with: off the list)
      "WHERE r.status != 'hidden' AND (r.status = 'flagged' OR r.id IN (SELECT run_id FROM reports)) " +
      "ORDER BY r.submitted_at DESC LIMIT 200",
    ).all()
    return json({ runs: results || [] })
  }

  fail(404, "not found")
}

export default {
  async fetch(req, env) {
    try {
      return await route(req, env)
    } catch (e) {
      if (e instanceof HttpError) return json({ error: e.message }, e.status)
      console.error(e && e.stack || e)
      return json({ error: "server error" }, 500)
    }
  },
}
