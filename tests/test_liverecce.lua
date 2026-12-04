-- The live recce (earthRally/liveRecce): a stage recced as it is driven, against a stand-in BeamNG.Earth whose road
-- graph is the ground round the car, built again as the car moves (its navgraph). Checks: how far a stage is read
-- from the reads' own extent, the line the run drives on (matched so far, then the organisers' line flagged as having
-- no road), the whole line matched and saved once the stage is all read (stamped with the auto recce's version), a
-- run left part way saving nothing, and the walk cache read in at the start.
local T = dofile(TESTS .. '/testlib.lua')

local files = {}
function jsonWriteFile(path, data) files[path] = data return true end
function jsonReadFile(path) return files[path] end
FS = { fileExists = function(_, path) return files[path] ~= nil end, findFiles = function() return {} end }
function log() end

local R = 6371008.8
local anchor = { lat = 47.0, lon = -123.0 }
local function toGame(lat, lon, h)
  local kx = math.rad(1) * R * math.cos(math.rad(anchor.lat))
  return (lon - anchor.lon) * kx, (lat - anchor.lat) * math.rad(1) * R, h or 0
end
local function toGeo(x, y, z)
  local kx = math.rad(1) * R * math.cos(math.rad(anchor.lat))
  return anchor.lat + y / (math.rad(1) * R), anchor.lon + x / kx, z or 0
end
local KY = math.rad(1) * R
local KX = KY * math.cos(math.rad(47.0))
local function ll(x, y) return 47.0 + y / KY, -123.0 + x / KX end

-- One road running east 6 km from the origin, a node every 50 m, with a gentle wiggle; the organisers' line drawn
-- along it, a few metres off and with its points far apart, as a map's is.
local road = {}
for i = 0, 120 do
  local x = i * 50
  local y = 20 * math.sin(x / 400)
  local la, lo = ll(x, y)
  road[#road + 1] = { la, lo, 100 + x / 100 }
end
local stageLine = {}
for i = 0, 30 do
  local x = i * 200
  local la, lo = ll(x, 20 * math.sin(x / 400) + 3)
  stageLine[#stageLine + 1] = { la, lo }
end

local car = { x = 0, y = 0 }
local graph = { serial = 0, nodes = {}, edges = {} }
local HALF = 1100
local function buildGraph()
  graph.serial = graph.serial + 1
  graph.anchor = 'A'
  graph.nodes, graph.edges = {}, {}
  local prev = nil
  for i, p in ipairs(road) do
    local x, y = toGame(p[1], p[2], p[3])
    local inside = math.abs(x - car.x) <= HALF and math.abs(y - car.y) <= HALF
    if inside then graph.nodes['n' .. i] = { x, y, p[3], 3.0 } end
    if inside and prev then graph.edges[#graph.edges + 1] = { 'n' .. (i - 1), 'n' .. i } end
    prev = inside
  end
end

beamngEarth_api = { toGeo = toGeo, toGame = toGame, ready = function() return true end,
  pose = function() local la, lo = toGeo(car.x, car.y, 0) return { lat = la, lon = lo } end,
  rebasing = function() return false end, earthVersion = function() return '1.10' end }
beamngEarth_core = { _state = function() return { anchorId = 'A' } end }
package.loaded['beamngEarth/navgraph'] = { currentGraph = function() return graph end }

local ar = require('earthRally/autoRecce')
local live = require('earthRally/liveRecce')
local events = require('earthRally/events')
ar.clock = function() return 0 end

local event = { id = 'ev' }
local stage = { id = 'ss1', line = stageLine, controls = {} }

T.check(live.available(), 'available with a navgraph round the car')

------------------------------------------------------------------------------------------ the pure parts
do
  local lr = live.new(event, stage)
  T.check(lr ~= nil, 'a live recce made')
  T.near(lr.total, 6000, 30, 'the organisers\' line measured')
  T.check(live.reach(lr) == 0, 'nothing read: reach 0')
  -- before anything is read, the whole line is the organisers', flagged
  local src = lr.source
  local allGap = true
  for _, p in ipairs(src.points) do if p[4] ~= 1 then allGap = false end end
  T.check(#src.points > 1000 and allGap, 'before any read: the organisers\' line, all flagged no road')
  T.check(src.mapKey == events.mapKey(stageLine), 'it carries the stage\'s map key')
  -- a read's extent: its nodes' box, taken in
  local nodes = {}
  for i = 1, 10 do local la, lo = ll(i * 100, 0) nodes['a' .. i] = { lat = la, lon = lo } end
  local la, lo = ll(500, 300)
  nodes.b = { lat = la, lon = lo }
  local r = live.rectFor(lr, nodes)
  T.near(r[1], 125, 0.5, 'box: west edge taken in')
  T.near(r[3], 975, 0.5, 'box: east edge taken in')
  T.check(live.rectFor(lr, { a1 = nodes.a1 }) == nil, 'one node says nothing about where a read reaches')
  -- with the car: at least the ground round it, and out to the farthest road
  r = live.rectFor(lr, nodes, { x = 0, y = 0 })
  T.near(r[1], -live.CAR_HALF_M + 25, 0.5, 'with the car: round the car to the west')
  T.near(r[3], 975, 0.5, 'with the car: out to the farthest road to the east')
  T.near(r[4], live.CAR_HALF_M - 25, 0.5, 'with the car: round the car to the north')
  -- cut
  local c = live.cut(lr, 1000)
  local last = c[#c]
  local fr = ar.frame(stageLine[1][1], stageLine[1][2])
  T.near(fr.xy(last[1], last[2]).x, 1000, 15, 'cut ends 1000 m along')
end

------------------------------------------------------------------------------------------ a drive
do
  files = {}
  events.forget()
  local lr = live.new(event, stage)
  local swaps, reaches = 0, {}
  local saved = nil
  -- drive east, a graph built every 400 m as BeamNG.Earth does; a frame every 25 m
  for x = 0, 6400, 25 do
    car.x, car.y = toGame(ll(x, 0))
    if x % 400 == 0 then buildGraph() end
    -- (frames: a read, its rays (none offline), the match)
    for _ = 1, 3 do
      if live.update(lr) then
        swaps = swaps + 1
        reaches[#reaches + 1] = { car = x, reach = lr.source.reachM, final = lr.final ~= nil }
      end
    end
    if lr.final and not lr.saved then live.save(lr) saved = x end
  end
  T.check(swaps >= 5, 'the line the run drives on was replaced as the stage was read (' .. swaps .. ' times)')
  local ahead = true
  for _, r in ipairs(reaches) do
    if not r.final and r.reach < r.car + 500 then ahead = false end
  end
  T.check(ahead, 'each new line reaches 500 m or more past the car')
  T.check(reaches[1] and reaches[1].reach > 700, 'the first read already reaches past 700 m (' ..
    tostring(reaches[1] and reaches[1].reach) .. ')')
  -- partway: matched first, the rest flagged
  T.check(lr.final ~= nil, 'the whole stage matched once it was all read')
  T.check(saved ~= nil and saved < 6000, 'saved before the car reached the end (at ' .. tostring(saved) .. ' m)')
  local f = files['/earthRally/matched/ev__ss1.json']
  T.check(f ~= nil, 'the matched line written')
  T.check(f and f.recceVersion == ar.VERSION, 'stamped with the auto recce\'s version')
  T.check(f and f.live == nil, 'the run\'s own flag is not written')
  T.check(f and (f.gapM or 1e9) < 50, 'all on the road (' .. tostring(f and f.gapM) .. ' m with no road)')
  local line, kind = events.stageLine('ev', 'ss1', stage)
  T.check(kind == 'matched' and line == f, 'the stage now runs on the saved line')
  T.check(not live.save(lr), 'saved once only')
end

------------------------------------------------------------------------------------------ partway
do
  files = {}
  events.forget()
  local lr = live.new(event, stage)
  for x = 0, 2000, 25 do
    car.x, car.y = toGame(ll(x, 0))
    if x % 400 == 0 then buildGraph() end
    for _ = 1, 3 do live.update(lr) end
  end
  local src = lr.source
  local firstGap = nil
  for i, p in ipairs(src.points) do if p[4] == 1 then firstGap = i break end end
  T.check(firstGap ~= nil and firstGap > 100, 'part read: matched points first, then the flagged rest')
  local tailOk = true
  for i = firstGap or 1, #src.points do if src.points[i][4] ~= 1 then tailOk = false end end
  T.check(tailOk, 'everything past the matched part is flagged')
  local fr = ar.frame(stageLine[1][1], stageLine[1][2])
  local e = src.points[#src.points]
  T.near(fr.xy(e[1], e[2]).x, 6000, 20, 'the line still runs to the end of the stage')
  T.check(lr.final == nil and not live.save(lr), 'a run left part way saves nothing')
  T.check(files['/earthRally/matched/ev__ss1.json'] == nil, 'no file')
end

------------------------------------------------------------------------------------------ stale and the cache
do
  files = {}
  events.forget()
  files['/earthRally/matched/ev__ss1.json'] = { points = { { 47, -123 }, { 47.001, -123 } }, mapKey = events.mapKey(stageLine) }
  local line = events.stageLine('ev', 'ss1', stage)
  T.check(line == nil, 'a line with no recce version is not run on')
  T.check(events.staleMatched('ev', 'ss1', stage) == true, 'it is stale')
  T.check(events.stageLineInfo('ev', 'ss1', stage) ~= nil, 'its times are still judged on it until it is replaced')
  -- a short recce beside a stale line: recced again as it is driven, not the short recce run off its end
  files['/earthRally/recce/ev__ss1.json'] = { format = 1, points = { { 47, -123 }, { 47.001, -123 } }, share = 0.5 }
  events.forget()
  T.check(events.stageLine('ev', 'ss1', stage) == nil, 'a short recce and a stale line: recced live')
  files['/earthRally/recce/ev__ss1.json'] = nil
  -- where it cannot be recced as it is driven, the stale line is still driven
  local nav = package.loaded['beamngEarth/navgraph']
  package.loaded['beamngEarth/navgraph'] = nil
  events.forget()
  local l2, k2 = events.stageLine('ev', 'ss1', stage)
  T.check(l2 ~= nil and k2 == 'matched', 'no road graph round the car: the stale line is still driven')
  package.loaded['beamngEarth/navgraph'] = nav
  events.forget()
  -- the cache: a stage read before is matched before the car moves
  local cache = require('earthRally/walkCache')
  local covered, read = 0, 0
  cache.covered = function() covered = covered + 1 return true end
  cache.read = function(lat, lon, half)
    read = read + 1
    local nodes, edges = {}, {}
    local fr = ar.frame(stageLine[1][1], stageLine[1][2])
    local c = fr.xy(lat, lon)
    local prev = nil
    for i, p in ipairs(road) do
      local q = fr.xy(p[1], p[2])
      local inside = math.abs(q.x - c.x) <= half + 200 and math.abs(q.y - c.y) <= half + 200
      if inside then nodes['n' .. i] = { lat = p[1], lon = p[2], alt = p[3] } end
      if inside and prev then edges[#edges + 1] = { 'n' .. (i - 1), 'n' .. i } end
      prev = inside
    end
    return { geoNodes = nodes, edges = edges, complete = true }
  end
  local lr = live.new(event, stage)
  T.check(live.readCache(lr) >= 3, 'the cache read along the stage')
  live.rematch(lr, true)
  T.check(lr.final ~= nil, 'a stage all in the cache is matched whole at once')
end

-- (the owner, 2026-12-02) the whole stage read and no road found for it: noted once, for the menu's Incomplete OSM data
do
  local saved = {}
  local had = events.saveNoRoad
  events.saveNoRoad = function(e, st, d) saved[#saved + 1] = { e = e, st = st, d = d } end
  local lr = { event = { id = 'ev' }, stage = { id = 'ss', line = { { 1, 2 }, { 1.01, 2 } } }, noRoad = { lengthM = 1100, gapM = 1100 } }
  T.check(live.saveNoRoad(lr) == true and #saved == 1 and saved[1].d.mapKey == events.mapKey(lr.stage.line)
    and saved[1].d.recceVersion == require('earthRally/autoRecce').VERSION, 'no road anywhere: noted, for this map and version')
  T.check(live.saveNoRoad(lr) == false and #saved == 1, 'and only once')
  T.check(live.saveNoRoad({ final = {}, noRoad = {} }) == false and live.saveNoRoad({}) == false, 'never with a line, or roads')
  events.saveNoRoad = had
end

T.done('test_liverecce')
