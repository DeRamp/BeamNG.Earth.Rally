// Offline test of Earth Traffic on the stats Worker (src/traffic.js): stats, bug reports to GitHub (a fake GitHub),
// the private bundle store (a fake R2), the limits and the dashboard page.   node server/test_traffic.mjs
import assert from "node:assert/strict"
import { gzipSync } from "node:zlib"
import { makeDb } from "./d1shim.mjs"

const here = new URL(".", import.meta.url)
const { db, D1 } = makeDb()
const r2 = new Map()
const BUNDLES = {
  put: async (k, v) => { r2.set(k, { body: v, uploaded: new Date() }) },
  get: async k => r2.has(k) ? { body: r2.get(k).body } : null,
  list: async () => ({ objects: [...r2].map(([key, o]) => ({ key, uploaded: o.uploaded })), truncated: false }),
  delete: async keys => keys.forEach(k => r2.delete(k)),
}
const env = { DB: D1, DASHBOARD_KEY: "k".repeat(32), GITHUB_TOKEN: "ghp_test", REPORT_ADMIN_KEY: "a".repeat(32), BUNDLES }
const gh = { calls: [], next: 100, states: {} }
globalThis.fetch = async (url, init = {}) => {
  const u = new URL(url), body = init.body ? JSON.parse(init.body) : null
  gh.calls.push({ method: init.method, path: u.pathname, body, auth: init.headers.authorization })
  let m
  if (init.method === "POST" && u.pathname === "/repos/DeRamp/beamng-earth-traffic/issues") {
    const n = gh.next++; gh.states[n] = "open"
    return new Response(JSON.stringify({ number: n }), { status: 201 })
  }
  if ((m = /\/issues\/(\d+)\/comments$/.exec(u.pathname))) return new Response("{}", { status: 201 })
  if ((m = /\/issues\/(\d+)$/.exec(u.pathname))) return new Response(JSON.stringify({ state: gh.states[m[1]] || "closed" }), { status: 200 })
  return new Response("{}", { status: 404 })
}
const ctx = { waitUntil() {} }
const worker = (await import(new URL("src/worker.js", here))).default
const T = await import(new URL("src/traffic.js", here))
const call = (path, init = {}) => worker.fetch(new Request("http://localhost" + path, init), env, ctx)
const post = (path, body, headers = {}) => call(path, { method: "POST", body: JSON.stringify(body), headers })
const hex = n => n.toString(16).padStart(32, "0")
const day = new Date().toISOString().slice(0, 10)

// ---- stats: app "traffic" goes to traffic_events / traffic_installs, never to Earth Rally's tables
const sess = hex(1), base = { session: sess, mod: "1.0.0", game: "0.38", earth: "1.10", day }
let r = await post("/v1/events", { app: "traffic", events: [
  { ...base, event: "session_start" },
  { ...base, event: "drive", region: "US-UT", grade: "real", minutes: 30 },
  { ...base, event: "drive", region: "US-UT", grade: "model", minutes: 12 },
  { ...base, event: "drive", region: "DE-BY", grade: "none", minutes: 5 },
  { ...base, event: "drive", region: "utah", grade: "real", minutes: 5 },          // bad region: dropped
  { ...base, event: "drive", region: "US-WA", grade: "great", minutes: 5 },       // bad grade: dropped
  { ...base, event: "drive", region: "US-WA", grade: "real", minutes: 0 },        // no minutes: dropped
  { ...base, event: "error", code: "micro_nil", module: "micro", message: "m".repeat(300) },
  { event: "install_seen", install: hex(9), mod: "1.0.0", day },
  { event: "install_seen", install: hex(9), mod: "1.0.0", day },
  { event: "install_seen", install: "Bob", day },
] })
assert.equal(r.status, 204)
assert.equal(db.prepare("SELECT COUNT(*) AS n FROM traffic_events").get().n, 5)
assert.equal(db.prepare("SELECT COUNT(*) AS n FROM traffic_installs").get().n, 1)
assert.equal(db.prepare("SELECT COUNT(*) AS n FROM events").get().n, 0)
assert.equal(db.prepare("SELECT COUNT(*) AS n FROM installs").get().n, 0)
assert.equal(db.prepare("SELECT MAX(length(message)) AS n FROM traffic_events").get().n, 200)
assert.equal(T.cleanTraffic({ ...base, event: "drive", region: "FI", grade: "nearby", minutes: 3.4 }).minutes, 3)
assert.equal(T.cleanTraffic({ ...base, event: "drive", region: "FI", grade: "nearby", minutes: 3, lat: 60.1 }).lat, undefined)
// Earth Rally's posts still go where they did
r = await post("/v1/events", { events: [{ session: hex(2), event: "session_start", day }] })
assert.equal(r.status, 204)
assert.equal(db.prepare("SELECT COUNT(*) AS n FROM events").get().n, 1)
db.exec("DELETE FROM events")

// ---- safe text for a public issue
assert.equal(T.safeText("hi @DeRamp see #12 <b>x</b> https://evil.example/a ```rm```"),
  "hi @​DeRamp see #​12 x [link removed] '''rm'''")
assert.equal(T.safeText("[click](http://x.y)"), "click")
assert.equal(T.safeText("a\n".repeat(100)).split("\n").length, 40)
assert.equal(T.field("I-80\nWB | **x**"), "I-80 WB x")
assert.equal(T.safeText("slow to <60 km/h\nthen >2 lanes"), "slow to ‹60 km/h\nthen >2 lanes")
assert.ok(!T.safeText("<!-- hide\nrest").includes("<"), "no open HTML comment survives")
assert.ok(!/evil/.test(T.safeText("see [d][1]\n[1]: //evil.example/x")), "no reference-style link")
assert.ok(!/evil/.test(T.safeText("go to //evil.example/x")), "no protocol-relative link")

// ---- reports
const rep = (n, extra = {}) => ({ app: "traffic", id: hex(1000 + n), reporter: hex(77), text: "Cars drive through each other near the ramp @someone",
  category: "lanes", mod: "1.0.0", game: "0.38", earth: "1.10", map: "beamng_earth", vehicle: "etk800", region: "US-UT",
  situation: { speed_kmh: 112.4, fps: 58, physics: 7, models: 140, tier: "near" }, errors: [], gps: true, screenshot: false, ...extra })
const bundle = gzipSync(Buffer.from(JSON.stringify({ log: "x", gps: { lat: 40.7, lon: -111.9 } }))).toString("base64")
r = await post("/v1/report", rep(1, { bundle }))
let a = await r.json()
assert.deepEqual([r.status, a.status, a.issue], [200, "issue", 100])
let made = gh.calls.find(c => c.method === "POST" && c.path.endsWith("/issues"))
assert.equal(made.auth, "Bearer ghp_test")
assert.deepEqual(made.body.labels, ["bug", "from-player", "in-game", "needs-triage"])
assert.match(made.body.title, /^\[In-game\] Cars in the wrong lanes: Cars drive through/)
assert.ok(made.body.body.includes("> Cars drive through each other near the ramp @​someone"))
assert.ok(made.body.body.includes("GPS attached (private bundle)"))
assert.ok(made.body.body.includes("112 km/h · 58 FPS · 7 physics cars"))
assert.ok(!/40\.7|111\.9/.test(made.body.body), "no coordinates in the public issue")
assert.ok(r2.has("traffic/" + hex(1001) + ".json.gz"))
// a resend of the same report is not a second issue
r = await post("/v1/report", rep(1, { bundle }))
a = await r.json()
assert.deepEqual([a.status, a.issue, a.repeat], ["issue", 100, true])
assert.equal(gh.calls.filter(c => c.method === "POST" && c.path.endsWith("/issues")).length, 1)
// bad reports
assert.equal((await post("/v1/report", rep(2, { text: "" }))).status, 400)
assert.equal((await post("/v1/report", rep(2, { id: "nope" }))).status, 400)
assert.equal((await post("/v1/report", rep(2, { app: "rally" }))).status, 400)
assert.equal((await post("/v1/report", rep(2, { bundle: "AAAAA" }))).status, 400)
// HTTPS only for reports and admin calls, away from localhost
assert.equal((await worker.fetch(new Request("http://x.workers.dev/v1/report", { method: "POST", body: "{}" }), env, ctx)).status, 400)
// "Something else" gets no bug label: triage decides
r = await post("/v1/report", rep(40, { category: "other", reporter: hex(40) }))
made = gh.calls.filter(c => c.method === "POST" && c.path.endsWith("/issues")).at(-1)
assert.deepEqual(made.body.labels, ["from-player", "in-game", "needs-triage"])
// one address, fresh reporter ids: five a day, then refused
const fromIp = (n) => post("/v1/report", rep(50 + n, { reporter: hex(50 + n) }), { "cf-connecting-ip": "203.0.113.9" })
for (let k = 0; k < T.PER_ADDRESS_DAY; k++) assert.equal((await fromIp(k)).status, 200)
assert.equal((await fromIp(9)).status, 429)
assert.ok(!db.prepare("SELECT 1 FROM traffic_reports WHERE id = ?").get(hex(1059)), "a refused report leaves no row")
assert.ok(!db.prepare("SELECT 1 FROM traffic_reports WHERE ip LIKE '%203.0.113%'").get(), "the address is never kept")
db.exec("DELETE FROM traffic_reports WHERE ip IS NOT NULL")
// GitHub unreachable: the inbox, not a 500
const realFetch = globalThis.fetch
globalThis.fetch = async () => { throw new Error("network down") }
r = await post("/v1/report", rep(60, { reporter: hex(60) }))
globalThis.fetch = realFetch
assert.equal(r.status, 200); assert.equal((await r.json()).status, "inbox")
db.exec("DELETE FROM traffic_reports WHERE id = '" + hex(1060) + "'")
assert.equal((await post("/v1/report", rep(2, { bundle: Buffer.from("not gzip").toString("base64") }))).status, 400)
// the same error twice: the second is a comment on the open issue
const err = ["lua/ge/extensions/hwTraffic/micro.lua:128: attempt to index local 'vf' (a nil value)"]
r = await post("/v1/report", rep(3, { errors: err, reporter: hex(5) }))
a = await r.json(); assert.equal(a.status, "issue"); const first = a.issue
r = await post("/v1/report", rep(4, { errors: ["lua/ge/extensions/hwTraffic/micro.lua:131: attempt to index local 'other' (a nil value)"], reporter: hex(6) }))
a = await r.json(); assert.deepEqual([a.status, a.issue], ["comment", first])
assert.ok(gh.calls.some(c => c.path.endsWith("/issues/" + first + "/comments") && c.body.body.startsWith("**Seen again**")))
// ... unless that issue was closed: then a new one
gh.states[first] = "closed"
r = await post("/v1/report", rep(5, { errors: err, reporter: hex(7) }))
a = await r.json(); assert.equal(a.status, "issue"); assert.notEqual(a.issue, first)
// three a day per reporter
r = await post("/v1/report", rep(6)); assert.equal(r.status, 200)
r = await post("/v1/report", rep(7)); assert.equal(r.status, 200)
r = await post("/v1/report", rep(8)); assert.equal(r.status, 429)
assert.equal((await r.json()).later, true)
// over the daily GitHub writes: the inbox
const fill = db.prepare("INSERT INTO traffic_reports (id, day, at, reporter, status) VALUES (?, ?, 0, ?, 'issue')")
for (let k = 0; k < T.GITHUB_WRITES_DAY; k++) fill.run(hex(5000 + k), day, "f".repeat(32))
const before = gh.calls.length
r = await post("/v1/report", rep(9, { reporter: hex(8) }))
a = await r.json(); assert.equal(a.status, "inbox"); assert.equal(gh.calls.length, before)
db.exec("DELETE FROM traffic_reports WHERE reporter = '" + "f".repeat(32) + "'")
// REPORT_MODE
env.REPORT_MODE = "off"
assert.equal((await post("/v1/report", rep(10, { reporter: hex(9) }))).status, 503)
env.REPORT_MODE = "inbox"
a = await (await post("/v1/report", rep(11, { reporter: hex(10) }))).json(); assert.equal(a.status, "inbox")
delete env.REPORT_MODE

// ---- admin: bundle and inbox need REPORT_ADMIN_KEY
assert.equal((await call("/v1/admin/report/" + hex(1001))).status, 401)
assert.equal((await call("/v1/admin/report/" + hex(1001), { headers: { authorization: "Bearer " + env.DASHBOARD_KEY } })).status, 401)
r = await call("/v1/admin/report/" + hex(1001), { headers: { authorization: "Bearer " + env.REPORT_ADMIN_KEY } })
assert.equal(r.status, 200); assert.equal(r.headers.get("content-type"), "application/gzip")
r = await call("/v1/admin/inbox", { headers: { authorization: "Bearer " + env.REPORT_ADMIN_KEY } })
const inbox = (await r.json()).inbox
assert.equal(inbox.length, 2); assert.match(inbox[0].body.title, /^\[In-game\]/)
r = await post("/v1/admin/report/" + inbox[0].id, { issue: 321 }, { authorization: "Bearer " + env.REPORT_ADMIN_KEY })
assert.equal(r.status, 204)
assert.equal(db.prepare("SELECT status, issue, body FROM traffic_reports WHERE id = ?").get(inbox[0].id).issue, 321)

// ---- the summary and the page
assert.equal((await call("/api/traffic/summary")).status, 401)
r = await call("/api/traffic/summary?days=30", { headers: { authorization: "Bearer " + env.DASHBOARD_KEY } })
const s = await r.json()
assert.deepEqual([s.players.all_time, s.players.today, s.totals.sessions, s.totals.minutes, s.totals.regions], [1, 1, 1, 47, 2])
assert.deepEqual(s.regions[0], { region: "US-UT", minutes: 42, sessions: 1, real: 30, nearby: 0, model: 12, none: 0 })
assert.equal(s.errors[0].code, "micro_nil")
assert.ok(s.reports.length >= 6)
// the maintainer's tests ("test": true from the helper's tester switch) stay out of the players' numbers
r = await post("/v1/events", { app: "traffic", test: true, events: [
  { event: "install_seen", install: hex(900), mod: "1.0.0", day },
  { event: "drive", session: hex(901), region: "US-WA", grade: "real", minutes: 30, mod: "1.0.0", day }] })
assert.equal(r.status, 204)
r = await post("/v1/report", rep(70, { reporter: hex(70), test: true }))
assert.equal((await r.json()).status, "issue")
made = gh.calls.filter(c => c.method === "POST" && c.path.endsWith("/issues")).at(-1)
assert.match(made.body.title, /^\[Test\] /); assert.ok(made.body.labels.includes("from-agent") && !made.body.labels.includes("from-player"))
// a tester sends up to TESTER_DAY a day (owner 2026-12-06: "max them at 100 per day"), not the players' three
{
  const tst = (n) => post("/v1/report", rep(2000 + n, { reporter: hex(71), test: true, text: "tester report " + n }),
    { "cf-connecting-ip": "198.51.100.7" })
  for (let n = 1; n <= T.TESTER_DAY; n++) assert.equal((await tst(n)).status, 200, "tester report " + n + " taken")
  r = await tst(T.TESTER_DAY + 1)
  assert.equal(r.status, 429)
  assert.match((await r.json()).error, /100 test reports a day/)
  // and the tester's reports do not use up a player's quota from the same address and reporter id
  r = await post("/v1/report", rep(2500, { reporter: hex(71), text: "player report" }), { "cf-connecting-ip": "198.51.100.7" })
  assert.equal(r.status, 200, "player pool counted on its own")
  db.exec("DELETE FROM traffic_reports WHERE reporter = '" + hex(71) + "'")
}
const key = { headers: { authorization: "Bearer " + env.DASHBOARD_KEY } }
const players = await (await call("/api/traffic/summary?days=30", key)).json()
assert.deepEqual([players.players.all_time, players.totals.minutes, players.tests], [1, 47, false])
assert.ok(!players.regions.some(x => x.region === "US-WA") && !players.reports.some(x => x.id === hex(1070)))
const mine = await (await call("/api/traffic/summary?days=30&tests=1", key)).json()
assert.deepEqual([mine.players.all_time, mine.totals.minutes, mine.regions[0].region, mine.tests], [1, 30, "US-WA", true])
assert.ok(mine.reports.some(x => x.id === hex(1070)))
r = await call("/traffic", { headers: {} })
assert.equal(r.status, 200)
const page = await r.text()
assert.ok(page.includes('<script src="/traffic.js"></script>') && !/<script>/.test(page))
assert.ok(page.includes('href="/dashboard"') && page.includes("Earth Traffic stats"))
const rally = await (await call("/dashboard")).text()
assert.ok(rally.includes('href="/traffic"'), "the rally page switches to traffic")
const js = await (await call("/traffic.js")).text()
new Function(js)
assert.ok(js.includes("/api/traffic/summary") && js.includes("function esc("))
assert.equal((await call("/traffic.js")).headers.get("content-security-policy").includes("script-src 'self'"), true)

// ---- prune: bundles older than 90 days go
r2.get("traffic/" + hex(1001) + ".json.gz").uploaded = new Date(Date.now() - 91 * 86400000)
await worker.scheduled({}, env)
assert.ok(!r2.has("traffic/" + hex(1001) + ".json.gz"))
console.log("test_traffic: ok")
