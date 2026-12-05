// Earth Traffic's page on the stats server (GET /traffic), beside Earth Rally's (/dashboard): the header's switch
// moves between the two. Same key (the browser keeps one, earthRallyDashboardKey), same look (the rally page's style
// block reused), its own numbers from /api/traffic/summary (traffic.js). Every value from the database is escaped.
// (Written without backticks or dollar-braces, so it can sit in String.raw.)
import { DASHBOARD_HTML } from "./dashboard.js"

const STYLE = DASHBOARD_HTML.match(/<style>[\s\S]*?<\/style>/)[0]

export const TRAFFIC_HTML = String.raw`<!doctype html>
<html lang="en">
<head>
<meta charset="utf-8">
<meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex">
<title>Earth Traffic stats</title>
` + STYLE + String.raw`
<style>
.tiles.t7 { grid-template-columns: repeat(7, 1fr); }
.stack { display: flex; height: 10px; border-radius: 0 4px 4px 0; overflow: hidden; min-width: 2px; }
.stack i { display: block; height: 10px; }
.g-real { background: #3987e5; } .g-nearby { background: #7fb0ee; } .g-model { background: #d95926; } .g-none { background: #6b6b66; }
.key { display: flex; gap: 14px; font-size: 12.5px; color: var(--ink2); margin-bottom: 8px; flex-wrap: wrap; }
.key i { display: inline-block; width: 10px; height: 10px; border-radius: 2px; margin-right: 5px; vertical-align: -1px; }
@media (max-width: 1100px) { .tiles.t7 { grid-template-columns: repeat(3, 1fr); } }
</style>
</head>
<body>
<header>
  <h1><span>Earth</span> Traffic stats</h1>
  <div class="apps"><a href="/dashboard">Earth Rally</a><a class="on" href="/traffic">Earth Traffic</a></div>
  <div class="range" id="who2"><span data-t="0">Players</span><span data-t="1">My tests</span></div>
  <div class="range" id="range"><span data-d="7">7 days</span><span data-d="30">30 days</span><span data-d="90">90 days</span><span data-d="365">12 months</span></div>
  <div class="who" id="who"></div>
</header>
<div id="lock" style="display:none">
  <h2>Stats key</h2>
  <p>Type the dashboard key (DASHBOARD_KEY). This browser keeps it for both mods.</p>
  <form id="lockForm"><input id="keyIn" type="password" autocomplete="current-password" autofocus>
    <div class="err" id="lockErr"></div><button type="submit">Open</button></form>
</div>
<main id="main" style="display:none">
<div id="banner" style="display:none; margin-bottom:14px; padding:10px 14px; border:1px solid #8a6a1a; border-radius:6px; color:var(--warn)"></div>
<div class="tiles t7" id="tiles"></div>
<div class="grid2">
  <div class="card"><h2>Players per day</h2><div class="sub" id="pSub"></div><svg id="pDaily" width="100%" height="200"></svg></div>
  <div class="card"><h2>Where to build data next</h2><div class="sub">Hours driven on roads with no real counts nearby (flow model or nothing)</div><div id="weak"></div></div>
</div>
<div class="card" style="margin-bottom:14px"><h2>Regions</h2><div class="sub" id="rSub"></div>
  <div class="key"><span><i class="g-real"></i>Real counts</span><span><i class="g-nearby"></i>Nearby counts</span><span><i class="g-model"></i>Flow model</span><span><i class="g-none"></i>No data</span></div>
  <div class="scrollx"><table id="regions"></table></div></div>
<div class="grid3">
  <div class="card"><h2>Mod version</h2><div class="sub">Sessions</div><div id="vMod"></div></div>
  <div class="card"><h2>Game version</h2><div class="sub">Sessions</div><div id="vGame"></div></div>
  <div class="card"><h2>BeamNG.Earth version</h2><div class="sub">Sessions</div><div id="vEarth"></div></div>
</div>
<div class="grid2">
  <div class="card"><h2>Bug reports</h2><div class="sub" id="repSub"></div><div class="scrollx"><table id="reports"></table></div></div>
  <div class="card"><h2>Errors</h2><div class="sub">Sent with stats, cleaned in the game</div><div class="scrollx"><table id="errors"></table></div></div>
</div>
<div class="foot">Players are random install numbers from players who said yes to stats, so these are lower bounds. Regions are country and state or province; no positions are sent with stats.</div>
</main>
<div class="tip" id="tip"></div>
<script src="/traffic.js"></script>
</body>
</html>
`

export const TRAFFIC_JS = String.raw`"use strict";
var KEY_NAME = "earthRallyDashboardKey";
var days = Number(localStorage.getItem("earthRallyDashboardDays")) || 30;
var data = null, repo = "DeRamp/beamng-earth-traffic";
var CATS = { lanes: "Wrong lanes", popping: "Popping in/out", touched: "Hit a fake car", stutter: "Stutter / FPS", crash: "Crash / error", other: "Other" };

function $(id) { return document.getElementById(id); }
function esc(s) {
  return String(s == null ? "" : s).replace(/[&<>"']/g, function (c) {
    return { "&": "&amp;", "<": "&lt;", ">": "&gt;", '"': "&quot;", "'": "&#39;" }[c];
  });
}
function num(n) { return (Number(n) || 0).toLocaleString("en-GB"); }
function hours(m) { m = Number(m) || 0; return m >= 600 ? num(Math.round(m / 60)) : (m / 60).toFixed(1); }
function rangeWords() { return days === 365 ? "12 months" : days + " days"; }
function key() { return localStorage.getItem(KEY_NAME) || ""; }
function lock(msg) {
  $("main").style.display = "none"; $("lock").style.display = "block"; $("lockErr").textContent = msg || "";
  $("who").textContent = ""; $("keyIn").focus();
}
$("lockForm").onsubmit = function (e) {
  e.preventDefault(); localStorage.setItem(KEY_NAME, $("keyIn").value.trim()); $("keyIn").value = ""; load();
};
function banner(msg) { $("banner").textContent = msg; $("banner").style.display = msg ? "block" : "none"; }

var asked = 0;
// Players (default) or only the maintainer's own test PCs; tests never mix into the players' numbers
var tests = localStorage.getItem("earthTrafficTests") === "1";
function load() {
  if (!key()) { lock(); return; }
  var mine = ++asked;
  fetch("/api/traffic/summary?days=" + days + (tests ? "&tests=1" : ""), { headers: { authorization: "Bearer " + key() }, cache: "no-store" })
    .then(function (r) {
      if (r.status === 401) { localStorage.removeItem(KEY_NAME); lock("That key did not work."); return null; }
      if (!r.ok) throw new Error("the server answered " + r.status);
      return r.json();
    })
    .then(function (d) { if (d && mine === asked) { data = d; days = d.days; repo = d.repo || repo; banner(""); draw(); } })
    .catch(function (err) {
      if (mine !== asked) return;
      if (data) banner("Could not load the stats: " + err.message + ". Showing the last ones loaded."); else lock("Could not load the stats: " + err.message);
    });
}

function hbars(id, rows, empty) {
  var max = rows.reduce(function (a, r) { return Math.max(a, Number(r[1]) || 0); }, 0);
  $(id).innerHTML = rows.length ? rows.map(function (r) {
    return "<div class='hbar-row'><div class='lbl'>" + esc(r[0] == null ? "unknown" : r[0]) + "</div><div class='track'><div style='width:" +
      (max ? (100 * r[1] / max).toFixed(1) : 0) + "%'></div></div><div class='num'>" + num(r[1]) + "</div></div>";
  }).join("") : "<div class='empty'>" + esc(empty || "Nothing yet.") + "</div>";
}

function stack(r, max) {
  var w = max ? 100 * r.minutes / max : 0, g = ["real", "nearby", "model", "none"];
  return "<div class='stack' style='width:" + w.toFixed(1) + "%' data-tip='" + esc(g.map(function (k) { return k + ": " + hours(r[k]) + " h"; }).join("\n")) + "'>" +
    g.map(function (k) { return r[k] ? "<i class='g-" + k + "' style='flex:" + Number(r[k]) + "'></i>" : ""; }).join("") + "</div>";
}

function draw() {
  $("lock").style.display = "none"; $("main").style.display = "block";
  document.querySelectorAll("#range span").forEach(function (s) { s.classList.toggle("on", Number(s.dataset.d) === days); });
  document.querySelectorAll("#who2 span").forEach(function (s) { s.classList.toggle("on", (s.dataset.t === "1") === tests); });
  banner(tests ? "Showing only your test PCs. Players' numbers are under Players." : "");
  var p = data.players || {}, t = data.totals || {}, rw = rangeWords();
  $("who").innerHTML = (t.last_day ? "Last event " + esc(t.last_day) + " · " : "No events yet · ") + "<a id='forget'>forget key</a>";
  $("forget").onclick = function () { localStorage.removeItem(KEY_NAME); lock(); };
  var tiles = [
    ["Players", num(p.all_time), "Unique installs, all time"],
    ["Active today", num(p.today), "Installs seen today"],
    ["Active 7 days", num(p.last7), "Installs, last 7 days"],
    ["Active " + rw, num(p.in_range), "Installs in range"],
    ["Sessions", num(t.sessions), "Games with stats on, " + rw],
    ["Hours driven", hours(t.minutes), "On highways, " + rw],
    ["Regions", num(t.regions), "Driven in, " + rw],
  ];
  $("tiles").innerHTML = tiles.map(function (x) {
    return "<div class='tile'><div class='k'>" + esc(x[0]) + "</div><div class='v'>" + esc(x[1]) + "</div><div class='d'>" + esc(x[2]) + "</div></div>";
  }).join("");
  $("pSub").textContent = "Unique installs per day, last " + rw;
  playersChart();
  var regions = data.regions || [], max = regions.reduce(function (a, r) { return Math.max(a, r.minutes); }, 0);
  $("rSub").textContent = "Hours driven per region, by how good the traffic data was there, " + rw;
  $("regions").innerHTML = "<tr><th>Region</th><th class='n'>Hours</th><th class='n'>Sessions</th><th class='n'>Real data</th><th style='width:45%'>Hours by data</th></tr>" +
    (regions.length ? regions.map(function (r) {
      var real = r.minutes ? Math.round(100 * ((r.real || 0) + (r.nearby || 0)) / r.minutes) + "%" : "–";
      return "<tr><td>" + esc(r.region) + "</td><td class='n'>" + hours(r.minutes) + "</td><td class='n'>" + num(r.sessions) + "</td><td class='n'>" + real + "</td><td>" + stack(r, max) + "</td></tr>";
    }).join("") : "<tr><td colspan='5' class='empty'>No drives yet.</td></tr>");
  var weak = regions.map(function (r) { return [r.region, Math.round(((r.model || 0) + (r.none || 0)) / 6) / 10]; })
    .filter(function (r) { return r[1] > 0; }).sort(function (a, b) { return b[1] - a[1]; }).slice(0, 12);
  hbars("weak", weak, "Every region driven has real counts.");
  var v = data.versions || {};
  hbars("vMod", (v.mod || []).map(function (r) { return [r.v, r.n]; }));
  hbars("vGame", (v.game || []).map(function (r) { return [r.v, r.n]; }));
  hbars("vEarth", (v.earth || []).map(function (r) { return [r.v, r.n]; }));
  var reps = data.reports || [];
  $("repSub").textContent = reps.length + " in " + rw + (data.mode !== "github" ? " · reports are in " + data.mode + " mode" : "");
  $("reports").innerHTML = "<tr><th>Day</th><th>Category</th><th>Region</th><th>Mod</th><th>Went to</th></tr>" +
    (reps.length ? reps.map(function (r) {
      var to = r.issue ? "<a class='lnk' href='https://github.com/" + esc(repo) + "/issues/" + Number(r.issue) + "' target='_blank' rel='noopener'>#" + Number(r.issue) + "</a>" +
        (r.status === "comment" ? " (seen again)" : "") : esc(r.status);
      return "<tr><td>" + esc(r.day) + "</td><td>" + esc(CATS[r.category] || r.category) + "</td><td>" + esc(r.region || "–") + "</td><td>" + esc(r.mod) + "</td><td>" + to + "</td></tr>";
    }).join("") : "<tr><td colspan='5' class='empty'>No reports yet.</td></tr>");
  var errs = data.errors || [];
  $("errors").innerHTML = "<tr><th>Error</th><th>Version</th><th class='n'>Sessions</th><th>Last</th></tr>" +
    (errs.length ? errs.map(function (e) {
      return "<tr><td data-tip='" + esc(e.message || "") + "'>" + esc(e.code) + " <span style='color:var(--muted)'>" + esc(e.module || "") + "</span></td><td>" + esc(e.mod) +
        "</td><td class='n'>" + num(e.sessions) + "</td><td>" + esc(e.last) + "</td></tr>";
    }).join("") : "<tr><td colspan='4' class='empty'>No errors.</td></tr>");
}

function playersChart() {
  var svg = $("pDaily"), W = svg.clientWidth || 600, H = 200, L = 34, B = 20;
  var rows = (data.players && data.players.daily) || [];
  if (!rows.length) { svg.innerHTML = "<text x='8' y='20'>No players yet.</text>"; return; }
  var max = Math.max(1, rows.reduce(function (a, r) { return Math.max(a, r.players); }, 0));
  var bw = (W - L) / rows.length, g = "";
  [0, 0.5, 1].forEach(function (f) {
    var y = (H - B) - f * (H - B - 10);
    g += "<line x1='" + L + "' x2='" + W + "' y1='" + y + "' y2='" + y + "' stroke='#2a2a28'/><text x='0' y='" + (y + 4) + "'>" + Math.round(f * max) + "</text>";
  });
  rows.forEach(function (r, i) {
    var h = (H - B - 10) * r.players / max, x = L + i * bw;
    g += "<rect x='" + (x + 1).toFixed(1) + "' y='" + (H - B - h).toFixed(1) + "' width='" + Math.max(1, bw - 2).toFixed(1) + "' height='" + h.toFixed(1) +
      "' fill='#3987e5' data-tip='" + esc(r.day + ": " + r.players + " players") + "'></rect>";
  });
  g += "<text x='" + L + "' y='" + (H - 4) + "'>" + esc(rows[0].day) + "</text><text x='" + (W - 70) + "' y='" + (H - 4) + "'>" + esc(rows[rows.length - 1].day) + "</text>";
  svg.innerHTML = g;
}

var tip = $("tip");
document.addEventListener("mousemove", function (e) {
  var t = e.target.closest ? e.target.closest("[data-tip]") : null;
  if (!t || !t.getAttribute("data-tip")) { tip.style.display = "none"; return; }
  tip.textContent = t.getAttribute("data-tip");
  tip.style.display = "block"; tip.style.left = (e.clientX + 14) + "px"; tip.style.top = (e.clientY + 10) + "px";
});
window.onresize = function () { if (data) playersChart(); };
document.querySelectorAll("#who2 span").forEach(function (s) {
  s.onclick = function () { tests = s.dataset.t === "1"; localStorage.setItem("earthTrafficTests", tests ? "1" : "0"); load(); };
});
document.querySelectorAll("#range span").forEach(function (s) {
  s.onclick = function () { days = Number(s.dataset.d); localStorage.setItem("earthRallyDashboardDays", days); load(); };
});
load();
`
