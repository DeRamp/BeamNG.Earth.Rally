-- A stop's service park in the game (earthRally/parkSite) against a stand-in game and BeamNG.Earth: the map round the
-- point read from the road map, the parking system's lot stalls and the buildings, the generator run a frame's share
-- at a time, the park put down (boards, tents, lanes, parked cars), the places the car stops at, a world shift, and
-- the park taken away once the car has left it. The generator itself: test_servicepark.lua.
local T = dofile(TESTS .. '/testlib.lua')

------------------------------------------------------------------------------------------ the stand-in game

local logs = {}
function log(level, tag, msg) logs[#logs + 1] = level .. ' ' .. tostring(msg) if level == 'E' then print('LOG E ' .. msg) end end

local Q = {}
Q.__index = Q
local function quat(x, y, z, w) return setmetatable({ x = x, y = y, z = z, w = w }, Q) end
function vec3(x, y, z) return { x = x or 0, y = y or 0, z = z or 0 } end
-- (a quaternion turning +Y to dir, about z; q * v turns v)
function quatFromDir(dir)
  local h = math.atan2(dir.y, dir.x) - math.pi / 2
  return quat(0, 0, math.sin(h / 2), math.cos(h / 2))
end
Q.__mul = function(q, v)
  local h = 2 * math.atan2(q.z, q.w)
  local c, s = math.cos(h), math.sin(h)
  return vec3(v.x * c - v.y * s, v.x * s + v.y * c, v.z)
end

-- BeamNG.Earth: a flat world round its origin, which can move (a rebase)
local R = 6371008.8
local anchor = { lat = 45.0, lon = -90.0 }
local function toGame(lat, lon, h)
  local kx = math.rad(1) * R * math.cos(math.rad(anchor.lat))
  return (lon - anchor.lon) * kx, (lat - anchor.lat) * math.rad(1) * R, h or 0
end
local function toGeo(x, y, z)
  local kx = math.rad(1) * R * math.cos(math.rad(anchor.lat))
  return anchor.lat + y / (math.rad(1) * R), anchor.lon + x / kx, z or 0
end
local car = { x = 0, y = -400, z = 100 }
local buildingsAsked, buildingsCb = 0, nil
beamngEarth_api = {
  version = function() return 1, 8 end,
  has = function(n) return n == 'transform' or n == 'buildings' or n == 'rebase' end,
  inWorld = function() return true end,
  ready = function() return true end,
  rebasing = function() return false end,
  pose = function()
    local lat, lon = toGeo(car.x, car.y)
    return { lat = lat, lon = lon, x = car.x, y = car.y, z = car.z, anchorLat = anchor.lat, anchorLon = anchor.lon, speed = 0 }
  end,
  toGame = toGame, toGeo = toGeo,
  buildings = function(lat, lon, opts, cb) buildingsAsked = buildingsAsked + 1 buildingsCb = cb return 7 end,
}

-- the player's car
local veh = {
  getPosition = function() return vec3(car.x, car.y, car.z) end,
  getJBeamFilename = function() return 'sunburst2' end,
  partConfig = 'vehicles/sunburst2/rally.pc',
}
function getPlayerVehicle() return veh end
-- the stage rays find flat ground at 100 m
function castRayStatic(from, dir, len)
  local d = from.z - 100
  if d >= 0 and d <= len then return d end
  return nil
end

-- scene objects
local objects, nextObj = {}, 0
local function newObj(class)
  nextObj = nextObj + 1
  local o = { class = class, fields = {}, id = nextObj, nodes = {} }
  function o:setField(k, _, v) self.fields[k] = v end
  function o:setPosRot(x, y, z, qx, qy, qz, qw) self.pos = { x, y, z } self.q = { qx, qy, qz, qw } end
  function o:registerObject(name) self.name = name objects[self.id] = self end
  function o:addObject() end
  function o:getID() return self.id end
  function o:getId() return self.id end
  function o:delete() objects[self.id] = nil end
  function o:insertNodeNoRegen(p, w) self.nodes[#self.nodes + 1] = { p.x, p.y, p.z, w } end
  function o:regenerate() self.regen = true end
  function o:queueLuaCommand(cmd) self.cmd = cmd end
  return o
end
function createObject(class) return newObj(class) end
scenetree = { MissionGroup = { addObject = function() end } }
scenetree.findObjectById = function(id) return objects[id] end
scenetree.findObject = function(name) for _, o in pairs(objects) do if o.name == name then return o end end end
scenetree.findClassObjects = function(class)
  local out = {}
  for _, o in pairs(objects) do if o.class == class then out[#out + 1] = o.name end end
  return out
end
local spawned = {}
core_vehicles = { spawnNewVehicle = function(model, o)
  local v = newObj('BeamNGVehicle')
  v.model, v.opts = model, o
  v:registerObject(o.vehicleName)
  spawned[#spawned + 1] = v
  return v
end }
local function count(class, shape)
  local n = 0
  for _, o in pairs(objects) do
    if o.class == class and (not shape or (o.fields.shapeName or ''):find(shape, 1, true)) then n = n + 1 end
  end
  return n
end

-- the map round the stop (game coordinates, the stop at the origin): an east-west road 30 m south of it with a
-- side road north at x = -60, a lot of stalls between them (curbside spots along the road too), a building east
local nodes = {}
local function node(name, x, y, r) nodes[name] = { pos = vec3(x, y, 100), radius = r or 3.5, links = {} } end
local function link(a, b, sp_) nodes[a].links[b] = { speedLimit = sp_ or 11 } nodes[b].links[a] = { speedLimit = sp_ or 11 } end
for i = -8, 8 do node('r' .. i, i * 50, -30) end
for i = -8, 7 do link('r' .. i, 'r' .. (i + 1)) end
node('s1', -60, -30) node('s2', -60, 60) link('s1', 's2')
link('r-1', 's1')
map = { getMap = function() return { nodes = nodes } end }
local spots = {}
local function spot(x, y, h, street)
  local q = quatFromDir(vec3(math.cos(math.rad(h)), math.sin(math.rad(h)), 0))
  spots[#spots + 1] = { pos = vec3(x, y, 100), rot = q, customFields = { hasTag = function(_, t) return street and t == 'street' end } }
end
for row = 0, 3 do
  local y = -22 + row * 16.5
  for i = 0, 23 do
    spot(-40 + 1.25 + i * 2.5, y + 2.5, 270)
    spot(-40 + 1.25 + i * 2.5, y + 7.5, 90)
  end
end
for i = 0, 10 do spot(-100 + i * 6, -25, 0, true) end
gameplay_parking = { getParkingSpots = function() return { sorted = spots } end }

local ps = require('earthRally/parkSite')
local props = require('earthRally/props')
local sp = require('earthRally/servicePark')
local placeLat, placeLon = toGeo(0, 0)

------------------------------------------------------------------------------------------ pure

T.check(ps.classOf(31) == 'motorway' and ps.classOf(27) == 'primary' and ps.classOf(24.6) == 'secondary' and ps.classOf(11) == 'residential'
  and ps.classOf(nil) == 'residential', 'classes from the speed limits')
do
  local fr = ps.frame(45, -90)
  local lat, lon = fr.toGeo(120, -35)
  local x, y = fr.toLocal(lat, lon)
  T.near(x, 120, 1e-6, 'frame: there and back (x)')
  T.near(y, -35, 1e-6, 'frame: there and back (y)')
  local gx, gy = toGame(lat, lon)
  T.near(gx, 120, 0.05, 'frame: local metres are the game\'s metres here (x)')
  T.near(gy, -35, 0.05, 'frame: (y)')
end
do
  local roads = ps.roadsFrom(nodes, function(x, y) return x, y end, 200)
  local n, big = 0, 0
  for _, r in ipairs(roads) do
    n = n + 1
    if r.class ~= 'residential' then big = big + 1 end
  end
  -- (within 200 m: r-3 .. r3, the links out to r-4 and r4, and the side road: each link once)
  T.check(n == 10 and big == 0, 'road map: each link once, within reach (' .. n .. ')')
  local far = ps.roadsFrom({ a = { pos = vec3(900, 0), links = { b = {} } }, b = { pos = vec3(950, 0), links = { a = {} } } },
    function(x, y) return x, y end, 200)
  T.check(#far == 0, 'road map: a road out of reach left out')
end
do
  local place = { lat = 45, lon = -90, type = nil, near = {
    { type = 'parc_expose', lat = 45.0003, lon = -90, d = 33 },
    { type = 'refuel', lat = 45.0001, lon = -90, d = 11, geocoded = true },
    { type = 'service', lat = 45, lon = -90, d = 0 } } }
  T.check(ps.purposeOf(place) == 'service', 'purpose: the nearest typed place round it says service (refuel 11 m)')
  local fr = ps.frame(45, -90)
  local h = ps.hintsOf(place, 'service', fr.toLocal)
  T.check(#h == 1 and h[1][3] == sp.GEOCODED_W, 'hints: the service\'s own places, a geocoded one weighed less; itself left out')
  T.check(ps.purposeOf({ type = 'parc_expose' }) == 'parc', 'purpose: a parc exposé by its own type')
end
do
  -- a layout's props: a tent is two gazebos (frame and cover) across its facing; yours has a table and chair; the
  -- boards face the way through the park where they stand
  local L = { lane = { { 0, -30 }, { 0, -10 }, { 10, 0 }, { 20, -10 }, { 20, -30 } }, purpose = 'service',
    stops = { bay = sp.rect(10, 0, 1, 0, 3, 1.75) },
    items = { { kind = 'tent', x = 10, y = 5, dx = 0, dy = -1, own = true }, { kind = 'tent', x = 20, y = 5, dx = 0, dy = -1 },
      { kind = 'tcIn', x = 2, y = -25, dx = 1, dy = 0 }, { kind = 'tcOut', x = 22, y = -25, dx = 1, dy = 0 },
      { kind = 'tcWarnIn', x = -25, y = -32, dx = 1, dy = 0 }, { kind = 'bay', x = 10, y = 0, dx = 1, dy = 0 } } }
  local pr, cars = ps.propsOf(L)
  local by = {}
  for _, o in ipairs(pr) do by[o.shape] = (by[o.shape] or 0) + 1 end
  T.check(by.gazeboFrame == 4 and by.gazeboCover == 4 and by.table == 1 and by.chair == 1 and by.tc == 2
    and by.tcEntry == 1, 'props: tents, your table and chair, boards and the warning')
  local tcIn, tcOut
  for _, o in ipairs(pr) do
    if o.shape == 'tc' and o.x < 10 then tcIn = o elseif o.shape == 'tc' then tcOut = o end
  end
  T.check(tcIn.dy > 0.99 and tcOut.dy < -0.99, 'props: Service in faces the cars coming in, Service out those leaving')
  local g = {}
  for _, o in ipairs(pr) do if o.shape == 'gazeboFrame' then g[#g + 1] = o end end
  T.check(math.abs(g[1].x - g[2].x) == 3 and g[1].y == 5, 'props: a tent\'s two gazebos side by side across it')
  T.check(#cars == 1 and cars[1].dy > 0.99, 'props: the other crew\'s car in front of its tent, nose to it')
end
do
  local L = { surface = 'gravel', pitches = { { cx = 0, cy = 0, ux = 0, uy = 1, hl = 4.5, hw = 3.5 } },
    ways = { { 0, 0, 30, 0, half = 3, kind = 'lane' }, { 0, 0, 0, 0, half = 3, kind = 'cross' } } }
  local s = ps.surfacesOf(L)
  T.check(#s == 2 and s[1].material == 'bne_dirt_gravel' and s[1].w == 7 and s[2].w == 6 and s[2].x0 < 0 and s[2].x1 > 30,
    'surfaces: a gravel park\'s pitches and lanes (a lane a little longer at both ends; a zero piece left out)')
  L.surface = 'lot'
  T.check(#ps.surfacesOf(L) == 0, 'surfaces: a lot\'s are its own')
end

do
  -- the parked cars scattered round the park: every so many places, from the nearest yours to the furthest
  local row = {}
  for i = 0, 19 do row[#row + 1] = { x = i * 3, y = 0, d = i * 3 } end
  local pick = ps.scatter(row, 3)
  T.check(#pick == 3 and pick[1].x == 0 and pick[2].x == 30 and pick[3].x == 57,
    'scatter: near, mid-way and far along a line of 20, not the 3 nearest yours')
  T.check(#ps.scatter(row, 40) == 20 and #ps.scatter({}, 6) == 0, 'scatter: no more than there are')
end

------------------------------------------------------------------------------------------ in the game

local place = { name = 'Fair Lot', lat = placeLat, lon = placeLon, type = 'service', near = {} }
local function frames(n) for _ = 1, n do ps.update(1 / 60) end end
ps.want({ key = 'ev:3', place = place, cars = 12, from = { { lat = select(1, toGeo(-400, -30)), lon = select(2, toGeo(-400, -30)) } },
  to = { { lat = select(1, toGeo(400, -30)), lon = select(2, toGeo(400, -30)) } } })
T.check(ps.phase() == 'wait' and ps.purpose() == 'service', 'want: waits for the car')
frames(5)
T.check(ps.phase() == 'wait' and buildingsAsked == 0, 'wait: the car far off, nothing read yet')
car.x, car.y = 0, -100
frames(1)
T.check(ps.phase() == 'gather' and buildingsAsked == 1, 'gather: the car near, the buildings asked for')
-- (BeamNG.Earth's answer: a building east of the lot, and a park)
local bLat0, bLon0 = toGeo(60, 0)
local bLat1, bLon1 = toGeo(90, 30)
-- (a first answer from disk, then the whole one: the whole one replaces it)
buildingsCb({ pending = true, places = {}, buildings = { { outline = { { lat = bLat0, lon = bLon0 }, { lat = bLat0, lon = bLon1 },
  { lat = bLat1, lon = bLon1 } } } } })
T.check(ps.phase() == 'gather' and #ps._state().buildings == 1, 'gather: a first answer kept, still waiting for the rest')
buildingsCb({ pending = false, places = { { name = 'Town Park', category = 'park', lat = bLat1, lon = bLon1 },
  { name = 'Car park', category = 'parking', lat = bLat0, lon = bLon0 } },
  buildings = { { outline = { { lat = bLat0, lon = bLon0 }, { lat = bLat0, lon = bLon1 }, { lat = bLat1, lon = bLon1 },
    { lat = bLat1, lon = bLon0 } } } } })
frames(1)
T.check(ps.phase() == 'gen', 'gen: worked out next')
local st = ps._state()
T.check(#st.parks == 1 and #st.buildings == 1, 'gather: the whole answer replaces the first (no building twice); a park among the places, not a car park')
local n = 0
while ps.phase() == 'gen' and n < 5000 do frames(1) n = n + 1 end
T.check(n > 1, 'gen: over more than one frame (' .. n .. ')')
T.check(ps.phase() == 'spawn' and st.best and st.best.kind == 'lot', 'gen: the lot chosen (' .. tostring(st.best and st.best.kind) .. ')')
frames(200)
T.check(ps.up(), 'spawn: put down')
T.check(#spawned <= 4, 'spawn: the parked cars one at a time (' .. #spawned .. ' after 3 s)')
frames(60 * 8)
local tents = 0
for _, it in ipairs(st.best.layout.items) do if it.kind == 'tent' then tents = tents + 1 end end
T.check(count('TSStatic', 'gazebo_mod_frame') == 2 * tents and count('TSStatic', 'time_control.dae') >= 1,
  'spawn: two gazebos a tent, the time control boards (' .. count('TSStatic', 'gazebo_mod_frame') .. ' for ' .. tents .. ')')
T.check(count('DecalRoad') == 0, 'spawn: a lot needs no lanes laid')
T.check(#spawned == math.min(ps.SHOW_CARS, tents - 1) and spawned[1].model == 'sunburst2'
  and spawned[1].opts.config == 'vehicles/sunburst2/rally.pc' and spawned[1].cmd:find('setFreeze', 1, true)
  and spawned[1].opts.autoEnterVehicle == false, 'spawn: a few parked rally cars like yours, held still (' .. #spawned .. ')')
-- (the places the car stops at)
local s = ps.stops()
T.check(s and s.inAt and s.outAt and s.bay and #s.lane >= 3, 'stops: in, bay, out and the way through')
local pos, dir = ps.bayPose()
local d, inside = ps.inBay(pos.x, pos.y, 0)
T.check(d < 1e-6 and inside, 'bay: its centre is in it')
local _, out = ps.inBay(pos.x + 10, pos.y + 10, 1.5)
T.check(not out, 'bay: 14 m off is not')
T.check(ps.carInside(pos.x, pos.y, 0), 'the bay is in the park')
T.check(not ps.carInside(0, -400, 10), 'the road 400 m south is not')
local gx, gy = toGame(s.inAt.lat, s.inAt.lon)
T.check(ps.toIn(gx, gy) < 1e-3, 'Service in: its distance')
-- (a frame with no origin to read: nothing put down again)
do
  local oldPose = beamngEarth_api.pose
  beamngEarth_api.pose = function() return nil end
  frames(2)
  beamngEarth_api.pose = oldPose
  frames(2)
  T.check(ps.up(), 'pose gap: still up')
  T.check(ps.phase() == 'up' and #spawned == math.min(ps.SHOW_CARS, tents - 1), 'pose gap: nothing put down again')
end
-- (a world shift: the park put down again where it was)
local before = count('TSStatic')
local tx, ty = toGame(s.bay.lat, s.bay.lon)
beamngEarth_api.rebasing = function() return true end
frames(1)
beamngEarth_api.rebasing = function() return false end
anchor = { lat = anchor.lat + 0.001, lon = anchor.lon }
car.y = car.y - 111.2
frames(1)
T.check(ps.phase() == 'spawn', 'rebase: put down again')
frames(200)
local tx2, ty2 = toGame(s.bay.lat, s.bay.lon)
local pos2 = ps.bayPose()
T.check(#spawned == math.min(ps.SHOW_CARS, tents - 1) and count('BeamNGVehicle') == #spawned,
  'rebase: the parked cars kept (they move with the world), none spawned again')
T.check(ps.up() and count('TSStatic') == before and math.abs(pos2.x - tx2) < 0.01 and math.abs(pos2.y - ty2) < 0.01
  and math.abs(ty2 - ty) > 100, 'rebase: the same park in the new frame')
-- (a teleport within the same park's reach moves the world's origin without a rebase: the parked cars, which did not
-- move, go and come again where they belong)
do
  local n0 = #spawned
  anchor = { lat = anchor.lat - 0.001, lon = anchor.lon }
  car.y = car.y + 111.2
  frames(1)
  frames(60 * 10)
  local ok = ps.up() and #spawned == n0 + math.min(ps.SHOW_CARS, tents - 1) and count('BeamNGVehicle') == math.min(ps.SHOW_CARS, tents - 1)
  T.check(ok, 'teleport: the parked cars put down again (' .. #spawned - n0 .. ' new, ' .. count('BeamNGVehicle') .. ' there)')
end
-- (left: it stays while the car is near, and goes once it is DROP_M away)
ps.leave()
frames(5)
T.check(ps.up(), 'leave: still there while the car is near')
car.y = car.y - 600
frames(1)
T.check(ps.phase() == nil and count('TSStatic') == 0 and count('BeamNGVehicle') == 0, 'leave: taken away once far')

-- (nothing fits: the rally's single board and tent instead)
nodes = {}
spots = {}
car.x, car.y = 0, -50
anchor = { lat = 45.0, lon = -90.0 }
ps.want({ key = 'ev:5', place = { name = 'Nowhere', lat = placeLat, lon = placeLon } })
frames(2)
buildingsCb({ pending = false, places = {}, buildings = {} })
n = 0
while ps.phase() ~= 'none' and ps.phase() ~= 'up' and n < 3000 do frames(1) n = n + 1 end
T.check(ps.phase() == 'none' and count('TSStatic') == 0, 'none: nothing put down where nothing fits')
-- (the same key again changes nothing; another clears it)
ps.want({ key = 'ev:5', place = { name = 'Nowhere', lat = placeLat, lon = placeLon } })
T.check(ps.phase() == 'none', 'want: the same stop again keeps what it has')
ps.clear()
T.check(ps.phase() == nil, 'clear')

-- (the buildings never answer: worked out without them)
nodes = {}
for i = -8, 8 do node('r' .. i, i * 50, -30) end
for i = -8, 7 do link('r' .. i, 'r' .. (i + 1)) end
buildingsAsked = 0
ps.want({ key = 'ev:7', place = { name = 'Late', lat = placeLat, lon = placeLon } })
frames(2)
T.check(ps.phase() == 'gather', 'buildings late: waiting')
for _ = 1, ps.BUILDINGS_WAIT_S * 60 + 5 do ps.update(1 / 60) if ps.phase() ~= 'gather' then break end end
T.check(ps.phase() == 'gen', 'buildings late: gone on without them')
buildingsCb({ pending = false, places = {}, buildings = { { outline = {} } } })
T.check(#(ps._state().buildings or {}) == 0, 'buildings late: an answer after the start changes nothing')
ps.clear()
-- (left while still being worked out: dropped at once)
ps.want({ key = 'ev:9', place = { name = 'Gone', lat = placeLat, lon = placeLon } })
frames(2)
ps.leave()
frames(1)
T.check(ps.phase() == nil, 'left before it was down: dropped')
-- (nothing put down on the player's car: the car stands on a tent's place)
do
  spots = {}
  for row = 0, 3 do
    local y = -22 + row * 16.5
    for i = 0, 23 do spot(-40 + 1.25 + i * 2.5, y + 2.5, 270) spot(-40 + 1.25 + i * 2.5, y + 7.5, 90) end
  end
  spawned = {}
  car.x, car.y = 0, -100
  ps.want({ key = 'ev:11', place = { name = 'Fair Lot', lat = placeLat, lon = placeLon, type = 'service' }, cars = 12 })
  frames(2)
  buildingsCb({ pending = false, places = {}, buildings = {} })
  frames(1)
  local k = 0
  while ps.phase() == 'gen' and k < 5000 do frames(1) k = k + 1 end
  -- (the car drove onto the first car's place meanwhile)
  local first = select(2, ps.propsOf(ps._state().best.layout))[1]
  local gx, gy = toGame(ps.frame(placeLat, placeLon).toGeo(first.x, first.y))
  car.x, car.y = gx, gy
  frames(60 * 10)
  local hit = false
  for _, v in ipairs(spawned) do
    if (v.opts.pos.x - gx) ^ 2 + (v.opts.pos.y - gy) ^ 2 < 1 then hit = true end
  end
  T.check(ps.up() and #spawned > 0 and not hit, 'no parked car spawned onto the player\'s')
  T.check(#spawned == ps.SHOW_CARS - 1, 'the others round it still put down (' .. #spawned .. ')')
  car.x, car.y = 0, -100
  frames(60 * 3)
  T.check(#spawned == ps.SHOW_CARS, 'and its own once the player has moved off it')
  ps.clear()
end
-- (still copies of the player's car: put down with the props, none of them real cars; kept off the player's car)
do
  local cs = require('earthRally/carShape')
  local oldPath = cs.path
  cs.path = function() return '/temp/earthRally/parkcars/sunburst2_x.dae' end
  spawned = {}
  car.x, car.y = 0, -100
  ps.want({ key = 'ev:12', place = { name = 'Still Lot', lat = placeLat, lon = placeLon, type = 'service' }, cars = 12 })
  frames(2)
  buildingsCb({ pending = false, places = {}, buildings = {} })
  frames(1)
  local k = 0
  while ps.phase() == 'gen' and k < 5000 do frames(1) k = k + 1 end
  local cars = select(2, ps.propsOf(ps._state().best.layout))
  local first = ps.scatter(cars, ps.SHOW_CARS)[1]
  local gx, gy = toGame(ps.frame(placeLat, placeLon).toGeo(first.x, first.y))
  car.x, car.y = gx, gy
  frames(60 * 2)
  T.check(ps.up() and #spawned == 0, 'still cars: no real car spawned')
  T.check(count('TSStatic', 'sunburst2_x.dae') == ps.SHOW_CARS - 1, 'still cars: all but the one under the player ('
    .. count('TSStatic', 'sunburst2_x.dae') .. ')')
  local colours, facing = {}, true
  for _, o in pairs(objects) do
    if (o.fields.shapeName or ''):find('sunburst2_x', 1, true) then
      colours[o.fields.instanceColor or '?'] = true
      -- (the model's front, -Y, turned by the object's yaw, along the place's way)
      local h = 2 * math.atan2(o.q[3], o.q[4])
      local fx, fy = math.sin(h), -math.cos(h)
      local px, py = o.pos[1], o.pos[2]
      local hit = nil
      for _, c in ipairs(cars) do
        local cx, cy = toGame(ps.frame(placeLat, placeLon).toGeo(c.x, c.y))
        if (cx - px) ^ 2 + (cy - py) ^ 2 < 0.01 then hit = c end
      end
      if not (hit and fx * hit.dx + fy * hit.dy > 0.99) then facing = false end
    end
  end
  T.check(facing, 'still cars: each faces its place\'s way')
  local nc = 0
  for _ in pairs(colours) do nc = nc + 1 end
  T.check(nc == ps.SHOW_CARS - 1 and not colours['?'], 'still cars: each its own paint (' .. nc .. ')')
  car.x, car.y = 0, -100
  frames(5)
  T.check(count('TSStatic', 'sunburst2_x.dae') == ps.SHOW_CARS, 'still cars: its own once the player has moved off')
  -- (a world shift: put down again with the props, as many)
  beamngEarth_api.rebasing = function() return true end
  frames(1)
  beamngEarth_api.rebasing = function() return false end
  anchor = { lat = anchor.lat + 0.001, lon = anchor.lon }
  car.y = car.y - 111.2
  frames(200)
  T.check(ps.up() and count('TSStatic', 'sunburst2_x.dae') == ps.SHOW_CARS and #spawned == 0,
    'still cars: put down again after a world shift')
  ps.clear()
  T.check(count('TSStatic', 'sunburst2_x.dae') == 0, 'still cars: taken away with the park')
  cs.path = oldPath
end
-- (a reload: the parked cars found by their names)
local v = core_vehicles.spawnNewVehicle('x', { vehicleName = ps.CAR_NAME .. 3 })
T.check(count('BeamNGVehicle') == 1, 'sweep: a parked car left by a reload')
ps.sweep()
T.check(count('BeamNGVehicle') == 0, 'sweep: taken away')

T.done('test_parksite')
