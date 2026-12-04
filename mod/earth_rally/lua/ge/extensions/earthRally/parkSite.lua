-- earthRally/parkSite: a rally stop's service park or parc exposé in the game. servicePark.lua works out where it goes
-- and how it is laid out; this reads the map round the stop for it, runs it a frame's share at a time, and puts the
-- park down: the time control boards, the crews' tents (yours open to the bay you stop in), the lanes where the park
-- has none of its own, and a few parked rally cars.
--
-- The map, from what the game has round the car (BeamNG.Earth loads ~450 m round it):
--   roads      the road map (map.getMap(): the AI's road graph), each link a piece of road, its class from its speed
--              limit (the graph has no classes); parking aisles and driveways are not in it
--   stalls     the parking system's lot stalls (gameplay_parking: BeamNG.Earth's spots, a curbside one tagged 'street')
--   buildings  BeamNG.Earth's footprints round the point (earthAdapter.buildings), and named parks (its places)
--   trees      the Forests' items round the point
--   ground     a ray down
-- The layout is kept in metres from the stop's point (x east, y north) and turned into game coordinates through its
-- lat / lon each time it is put down, so a world shift (a rebase) only puts it down again.
--
-- Its life: want(stop) -> 'wait' until the car is within GATHER_M of the point -> 'gather' (the buildings asked for)
-- -> 'gen' (servicePark.generate in a coroutine, SLICE_S a frame) -> 'spawn' (SPAWN_PER_FRAME objects a frame) ->
-- 'up'; 'none' when nothing fits (the rally's single board and tent then, as before). leave(): taken away once the
-- car is DROP_M away; clear(): at once.
local M = {}

local sp = require('earthRally/servicePark')
local props = require('earthRally/props')
local earth = require('earthRally/earthAdapter')
local geo = require('earthRally/geo')
local carShape = require('earthRally/carShape')

local logTag = 'earthRally'
local sqrt, floor, min, max, abs = math.sqrt, math.floor, math.min, math.max, math.abs

M.GATHER_M = 250           -- the park worked out once the car is this near the stop's point (the map is in round it)
M.WORLD_R = 350            -- the map read this far round the point (the park within RADIUS_M of it; the game holds
                           -- ~450 m round the car, read GATHER_M from the point)
M.BUILDINGS_WAIT_S = 8     -- BeamNG.Earth's answer with the buildings waited for this long, then gone on without
M.SLICE_S = 0.004          -- the generator's share of a frame
M.GEN_MAX_S = 60           -- ... and given up after this long in all
M.SPAWN_PER_FRAME = 16
M.CAR_EVERY_S = 1.0        -- the parked cars one at a time (each a whole vehicle to load)
M.CLEAR_CAR_M = 6.0        -- no parked car this near the player's car (one spawned into it throws both: tried again
                           -- later, at the queue's end) ...
M.CLEAR_PROP_M = 4.5       -- ... a tent or board this near (both tried again once the player has moved off)
M.DROP_M = 450             -- a park left behind: taken away once the car is this far from its point
M.SHOW_CARS = 6            -- parked rally cars, scattered round the park (the owner, 2026-12-04): still copies of
                           -- the player's car (carShape), or real frozen cars when there is no copy to be had
M.CAR_COLORS = {           -- the copies' paint, one each in turn
  '0.80 0.05 0.05 1', '0.05 0.20 0.65 1', '0.92 0.92 0.90 1', '0.08 0.08 0.09 1', '0.95 0.65 0.05 1',
  '0.10 0.45 0.20 1', '0.55 0.57 0.60 1', '0.95 0.40 0.05 1',
}
M.HINT_TYPES = {
  service = { service = true, remote_service = true, flexi_service = true, regroup = true, refuel = true,
    registration = true, other = true },
  parc = { parc_expose = true, parc_ferme = true, ceremonial_start = true, podium = true, other = true },
}
-- the lanes it lays on open ground: their look (BeamNG.Earth's own materials)
M.MATERIAL = { gravel = 'bne_dirt_gravel', asphalt = 'road_asphalt_2lane' }
M.CAR_NAME = 'earthRally_parkCar_'      -- (the parked cars' names: a Lua reload's sweep finds them by it)
M.MAX_CAR_NAMES = 64

------------------------------------------------------------------------------------------ pure

-- A road's class from its speed limit (m/s): the road map has none, and the generator keeps big roads clear.
function M.classOf(speed)
  speed = tonumber(speed) or 0
  if speed >= 29 then return 'motorway' end     -- (65 mph and up)
  if speed >= 26 then return 'primary' end      -- (58 mph: a country road at 55 is a secondary, not kept clear)
  if speed >= 20 then return 'secondary' end
  if speed >= 15 then return 'tertiary' end
  return 'residential'
end

-- The road map's links round the point as the generator's roads: nodes { name = { pos = {x, y}, radius, links =
-- { name2 = { speedLimit } } } } in game coordinates, toLocal(x, y) -> x, y in metres from the point. Each link once,
-- within reach (either end).
function M.roadsFrom(nodes, toLocal, reach)
  local out, near = {}, {}
  for name, n in pairs(nodes or {}) do
    local p = n.pos
    if p then
      local x, y = toLocal(p.x or p[1], p.y or p[2])
      if x and y then near[name] = { x, y, sqrt(x * x + y * y) <= reach } end
    end
  end
  for name, n in pairs(nodes or {}) do
    local a = near[name]
    for other, l in pairs(n.links or {}) do
      local b = near[other]
      if a and b and tostring(name) < tostring(other) and (a[3] or b[3]) then
        local o = nodes[other]
        local half = max(2.5, min(tonumber(n.radius) or 3, tonumber(o and o.radius) or 3))
        out[#out + 1] = { pts = { { a[1], a[2] }, { b[1], b[2] } }, half = half,
          class = M.classOf(type(l) == 'table' and l.speedLimit) }
      end
    end
  end
  return out
end

-- What the stop is for and the organisers' points round it: purpose, hints { { x, y, w } } (metres from the point).
-- place: the stop's { lat, lon, type, near = { { type, lat, lon, d, geocoded } } } (pack.lua).
function M.purposeOf(place)
  local near = {}
  for _, n in ipairs(place and place.near or {}) do
    if (n.d or 0) > 3 then near[#near + 1] = { type = n.type, d = n.d } end
  end
  return sp.purposeOf(place and place.type, near)
end
function M.hintsOf(place, purpose, toLocalGeo)
  local out = {}
  local types = M.HINT_TYPES[purpose] or {}
  for _, n in ipairs(place and place.near or {}) do
    if (n.d or 0) > 3 and types[n.type or ''] then
      local x, y = toLocalGeo(n.lat, n.lon)
      out[#out + 1] = { x, y, n.geocoded and sp.GEOCODED_W or 1.0 }
    end
  end
  return out
end

-- Local metres (x east, y north) from (lat0, lon0) and back: the frame the generator works in.
local R_EARTH = 6371008.8
function M.frame(lat0, lon0)
  local ky = math.rad(1) * R_EARTH
  local kx = ky * math.cos(math.rad(lat0))
  return {
    toGeo = function(x, y) return lat0 + y / ky, lon0 + x / kx end,
    toLocal = function(lat, lon) return (lon - lon0) * kx, (lat - lat0) * ky end,
  }
end

-- The props of a layout: { { shape, x, y, dx, dy } } in local metres, (dx, dy) the way the model's +Y faces; and the
-- parked cars' places { { x, y, dx, dy, d (m from yours) } }, nearest yours first.
-- Tents: the 6 x 3 tent is two 3 x 3 gazebos side by side across its facing, yours with a table and chair at its back.
-- Time control boards face the cars coming up to them: along the way through the park (layout.lane) where it is
-- nearest them; the warnings along their own heading.
local function nearestLaneDir(lane, x, y)
  local best, bx, by = math.huge, 0, 1
  for i = 2, #(lane or {}) do
    local a, b = lane[i - 1], lane[i]
    local dx, dy = b[1] - a[1], b[2] - a[2]
    local l2 = dx * dx + dy * dy
    if l2 > 1e-6 then
      local t = max(0, min(1, ((x - a[1]) * dx + (y - a[2]) * dy) / l2))
      local px, py = a[1] + dx * t - x, a[2] + dy * t - y
      local d = px * px + py * py
      if d < best then
        local l = sqrt(l2)
        best, bx, by = d, dx / l, dy / l
      end
    end
  end
  return bx, by
end
M._nearestLaneDir = nearestLaneDir

function M.propsOf(layout)
  local out, cars = {}, {}
  local function add(shape, x, y, dx, dy)
    local l = sqrt(dx * dx + dy * dy)
    if l < 1e-6 then dx, dy, l = 0, 1, 1 end
    out[#out + 1] = { shape = shape, x = x, y = y, dx = dx / l, dy = dy / l }
  end
  local own = nil
  for _, it in ipairs(layout.items or {}) do
    if it.kind == 'car' and it.own then own = it end
  end
  local bay = layout.stops and layout.stops.bay
  local ox, oy = (own and own.x) or (bay and bay.cx) or 0, (own and own.y) or (bay and bay.cy) or 0
  for _, it in ipairs(layout.items or {}) do
    local k = it.kind
    if k == 'tent' then
      local fx, fy = it.dx, it.dy
      local fl = sqrt(fx * fx + fy * fy)
      if fl < 1e-6 then fx, fy, fl = 0, 1, 1 end
      fx, fy = fx / fl, fy / fl
      local sx, sy = -fy, fx                  -- (across: the tent's long side)
      for _, s in ipairs({ -1.5, 1.5 }) do
        add('gazeboFrame', it.x + sx * s, it.y + sy * s, fx, fy)
        add('gazeboCover', it.x + sx * s, it.y + sy * s, fx, fy)
      end
      if it.own then
        -- (at the back, the table across it and the chair before it)
        add('table', it.x - fx * 0.8, it.y - fy * 0.8, sx, sy)
        add('chair', it.x - fx * 0.1 + sx * 0.6, it.y - fy * 0.1 + sy * 0.6, -fx, -fy)
      end
    elseif k == 'tcIn' or k == 'tcOut' or k == 'tcInOut' then
      local dx, dy = nearestLaneDir(layout.lane, it.x, it.y)
      -- (the way out's boards face the cars leaving: the lane's last stretch runs out through them)
      add('tc', it.x, it.y, dx, dy)
    elseif k == 'tcWarnIn' or k == 'tcWarnOut' then
      add('tcEntry', it.x, it.y, it.dx, it.dy)
    elseif k == 'car' and not it.own and not it.empty then
      cars[#cars + 1] = { x = it.x, y = it.y, dx = it.dx, dy = it.dy, d = sqrt((it.x - ox) ^ 2 + (it.y - oy) ^ 2) }
    end
  end
  -- (a service park's other crews: a car at the tents nearest yours, nose in under the tent, in their pitch's bay)
  if #cars == 0 and layout.purpose ~= 'parc' then
    for _, it in ipairs(layout.items or {}) do
      if it.kind == 'tent' and not it.own then
        local fx, fy = it.dx, it.dy
        local fl = max(1e-6, sqrt(fx * fx + fy * fy))
        fx, fy = fx / fl, fy / fl
        -- (in front of its tent, nose to it: the car's middle 1.5 + 2.6 m out from the tent's)
        local x, y = it.x + fx * 4.1, it.y + fy * 4.1
        cars[#cars + 1] = { x = x, y = y, dx = -fx, dy = -fy, d = sqrt((x - ox) ^ 2 + (y - oy) ^ 2) }
      end
    end
  end
  table.sort(cars, function(a, b) return a.d < b.d end)
  return out, cars
end

-- n of the places spread round the park: places come nearest yours first, and every so many is taken from the
-- nearest to the furthest, so the cars stand near, mid-way and far, not all on the park's edges (the same places
-- every time for the same park).
function M.scatter(places, n)
  local out, k = {}, #places
  if k == 0 or n <= 0 then return out end
  if n >= k then for i = 1, k do out[i] = places[i] end return out end
  if n == 1 then return { places[1] } end
  for j = 0, n - 1 do out[#out + 1] = places[1 + floor(j * (k - 1) / (n - 1) + 0.5)] end
  return out
end

-- The lanes and pitches to lay on open ground (a gravel or asphalt surface; a lot's are its own): { { material,
-- x0, y0, x1, y1, w } } in local metres, pitches first (drawn under the lanes).
function M.surfacesOf(layout)
  local mat = M.MATERIAL[layout.surface or '']
  if not mat then return {} end
  local out = {}
  for _, p in ipairs(layout.pitches or {}) do
    -- (a pitch: its long side hl along u, as a strip hw wide either side of its centre line)
    local ax, ay = p.cx - p.ux * p.hl, p.cy - p.uy * p.hl
    local bx, by = p.cx + p.ux * p.hl, p.cy + p.uy * p.hl
    out[#out + 1] = { material = mat, x0 = ax, y0 = ay, x1 = bx, y1 = by, w = 2 * p.hw, priority = 21 }
  end
  for _, w in ipairs(layout.ways or {}) do
    if w.kind == 'lane' or w.kind == 'cross' or w.kind == 'access' then
      local half = w.half or 3
      -- (each piece a little longer, so the joins at the corners are covered)
      local dx, dy = w[3] - w[1], w[4] - w[2]
      local l = sqrt(dx * dx + dy * dy)
      if l > 1e-6 then
        local ex, ey = dx / l * half * 0.5, dy / l * half * 0.5
        out[#out + 1] = { material = mat, x0 = w[1] - ex, y0 = w[2] - ey, x1 = w[3] + ex, y1 = w[4] + ey, w = 2 * half,
          priority = 20 }
      end
    end
  end
  return out
end

------------------------------------------------------------------------------------------ the game

local P = nil        -- the park: { key, place, purpose, opts, phase, frame, best, objs, cars, left, t, anchor, ... }

local function say(level, msg) if log then log(level, logTag, 'park: ' .. msg) end end


-- (the frame's conversions: local metres <-> game x, y; nil before the world is there. Over a few hundred metres the
-- two are an affine map: fitted from three points through lat / lon, and fitted again when the world's origin moves,
-- so thousands of map nodes and trees cost no API call each)
local function fit()
  -- (the origin read once a frame, M.update: earth.anchor() asks BeamNG.Earth for the whole pose)
  if not P.anchorNow then P.anchorNow = { earth.anchor() } end
  local la, lo = P.anchorNow[1], P.anchorNow[2]
  if P.fit and P.fit.la == la and P.fit.lo == lo then return P.fit end
  local function g(x, y)
    local lat, lon = P.frame.toGeo(x, y)
    return earth.toGame(lat, lon, 0)
  end
  local ox, oy = g(0, 0)
  local ex, ey = g(100, 0)
  local nx, ny = g(0, 100)
  if not (ox and ex and nx) then return nil end
  local a, b, c, d = (ex - ox) / 100, (nx - ox) / 100, (ey - oy) / 100, (ny - oy) / 100
  local det = a * d - b * c
  if math.abs(det) < 1e-9 then return nil end
  P.fit = { la = la, lo = lo, ox = ox, oy = oy, a = a, b = b, c = c, d = d, det = det }
  return P.fit
end
local function toGameXY(x, y)
  local f = fit()
  if not f then return nil end
  return f.ox + f.a * x + f.b * y, f.oy + f.c * x + f.d * y
end
local function gameToLocal(gx, gy)
  local f = fit()
  if not (f and gx) then return nil end
  local dx, dy = gx - f.ox, gy - f.oy
  return (f.d * dx - f.b * dy) / f.det, (-f.c * dx + f.a * dy) / f.det
end
-- a local direction in game coordinates (the frame may be turned against the game's axes)
local function dirToGame(x, y, dx, dy)
  local ax, ay = toGameXY(x, y)
  local bx, by = toGameXY(x + dx, y + dy)
  if not (ax and bx) then return dx, dy end
  local l = sqrt((bx - ax) ^ 2 + (by - ay) ^ 2)
  if l < 1e-6 then return dx, dy end
  return (bx - ax) / l, (by - ay) / l
end

local function carGame()
  local veh = getPlayerVehicle and getPlayerVehicle(0)
  if not veh then return nil end
  local ok, p = pcall(function() return veh:getPosition() end)
  return ok and p or nil
end

local function groundAt(gx, gy, z0)
  local z, found = props._ground(gx, gy, z0 or 0)
  return z, found
end

-- The parking system's lot stalls round the point, as the generator's: { { x, y, heading } } (local metres).
local function stallsNear(reach)
  local out = {}
  local gp = rawget(_G, 'gameplay_parking')
  if not (gp and gp.getParkingSpots) then return out end
  local ok, spots = pcall(gp.getParkingSpots)
  if not ok or type(spots) ~= 'table' then return out end
  local list = spots.sorted or spots.objects or spots
  local function each(ps)
    if type(ps) ~= 'table' and type(ps) ~= 'userdata' then return end
    local okS = pcall(function()
      local street = ps.customFields and ps.customFields.hasTag and ps.customFields:hasTag('street')
      if street then return end
      local pos, rot = ps.pos, ps.rot
      if not (pos and rot) then return end
      local x, y = gameToLocal(pos.x, pos.y)
      if not x or sqrt(x * x + y * y) > reach then return end
      local f = rot * vec3(0, 1, 0)
      local fx, fy = gameToLocal(pos.x + f.x, pos.y + f.y)
      if not fx then return end
      out[#out + 1] = { x = x, y = y, heading = math.deg(math.atan2(fy - y, fx - x)) }
    end)
    if not okS then return end
  end
  if list[1] ~= nil then for _, ps in ipairs(list) do each(ps) end
  else for _, ps in pairs(list) do each(ps) end end
  return out
end

-- The Forests' items round the point: { { x, y } } (local metres). Nothing when this game cannot list them.
local treesSaid = false
local function treesNear(reach, z0)
  local out = {}
  local ok, why = pcall(function()
    local names = scenetree.findClassObjects and scenetree.findClassObjects('Forest') or {}
    local cx, cy = toGameXY(0, 0)
    if not cx then return end
    for _, name in ipairs(names) do
      local f = scenetree.findObject(name)
      local fd = f and f:getData()
      if fd and fd.getItemsCircle then
        -- (a geotile's Forest is moved by its transform at a rebase, its items not: their places in the game are the
        -- Forest's position plus their own; a Forest made again where it is has none)
        local fp = f.getPosition and f:getPosition() or nil
        local ox, oy = fp and fp.x or 0, fp and fp.y or 0
        local items = fd:getItemsCircle(vec3(cx - ox, cy - oy, z0 or 0), reach)
        for _, it in ipairs(items or {}) do
          local p = it:getPosition()
          local x, y = gameToLocal(p.x + ox, p.y + oy)
          if x then out[#out + 1] = { x, y } end
        end
      end
    end
  end)
  if not ok and not treesSaid then
    treesSaid = true
    say('W', 'the trees round a park could not be read (' .. tostring(why) .. '): laid out without them')
  end
  return out
end

-- The road map's nodes (props' own reader).
local function mapNodes()
  local mp = rawget(_G, 'map')
  if not (mp and mp.getMap) then return nil end
  local ok, m = pcall(mp.getMap)
  return ok and m and m.nodes or nil
end

-- What the stop needs: stop = { key, place = { lat, lon, type, near, name }, cars, from = { {lat, lon} },
-- to = { {lat, lon} } }. The same key again: nothing new.
function M.want(stop)
  if not (stop and stop.place and stop.place.lat) then return end
  if P and P.key == stop.key then
    P.left = nil
    return
  end
  M.clear()
  local fr = M.frame(stop.place.lat, stop.place.lon)
  local purpose = M.purposeOf(stop.place)
  P = { key = stop.key, place = stop.place, purpose = purpose, frame = fr, phase = 'wait', t = 0, objs = {},
    cars = {}, roads = {} }
  local function pts(list)
    local out = {}
    for _, q in ipairs(list or {}) do
      if q and q.lat then
        local x, y = fr.toLocal(q.lat, q.lon)
        out[#out + 1] = { x, y }
      end
    end
    return out
  end
  P.opts = { purpose = purpose, cars = stop.cars, from = pts(stop.from), to = pts(stop.to) }
  P.hints = M.hintsOf(stop.place, purpose, fr.toLocal)
  say('I', string.format('%s at %s: worked out once the car is near (%s, %s cars)', stop.key, tostring(stop.place.name),
    purpose, tostring(stop.cars or '?')))
end

function M.phase() return P and P.phase or nil end
function M.purpose() return P and P.purpose or nil end
function M.key() return P and P.key or nil end
function M.up() return P ~= nil and P.phase == 'up' end
-- Still working it out (a teleport waits for it).
function M.working() return P ~= nil and (P.phase == 'wait' or P.phase == 'gather' or P.phase == 'gen' or P.phase == 'spawn') end

-- The places the car stops at, in lat / lon: { inAt, bay = { lat, lon, dx, dy (game) }, outAt, lane = { {lat, lon}... } }
-- or nil while the park is not laid out.
function M.stops()
  if not (P and P.best and P.best.layout) then return nil end
  local L = P.best.layout
  local st = L.stops or {}
  local function g(q) if not q then return nil end local lat, lon = P.frame.toGeo(q[1], q[2]) return { lat = lat, lon = lon } end
  local out = { inAt = g(st.inAt), outAt = g(st.outAt) }
  if st.bay then
    local b = g({ st.bay.cx, st.bay.cy })
    b.ux, b.uy = st.bay.ux, st.bay.uy
    b.hl, b.hw = st.bay.hl, st.bay.hw
    out.bay = b
  end
  out.lane = {}
  for _, q in ipairs(L.lane or {}) do out.lane[#out.lane + 1] = g(q) end
  return out
end

-- The car's place in its bay, game coordinates: pos { x, y }, dir { x, y } (along the bay, the way out), or nil.
function M.bayPose()
  if not (P and P.best and P.best.layout and P.best.layout.stops.bay) then return nil end
  local b = P.best.layout.stops.bay
  local x, y = toGameXY(b.cx, b.cy)
  if not x then return nil end
  local dx, dy = dirToGame(b.cx, b.cy, b.ux, b.uy)
  -- (its height from the ground there, looked for from the park's own height, not the car's)
  local z, found = groundAt(x, y, P.z0 or 0)
  return { x = x, y = y, z = found and z or nil }, { x = dx, y = dy }
end

-- How far (m) game point (gx, gy) is from the bay's centre, and whether it is inside the bay grown by m; nil, nil
-- while there is none.
function M.inBay(gx, gy, m)
  if not (P and P.phase == 'up' and P.best.layout.stops.bay) then return nil end
  local x, y = gameToLocal(gx, gy)
  if not x then return nil end
  local b = P.best.layout.stops.bay
  local dx, dy = x - b.cx, y - b.cy
  local a = dx * b.ux + dy * b.uy
  local c = -dx * b.uy + dy * b.ux
  return sqrt(dx * dx + dy * dy), abs(a) <= b.hl + (m or 0) and abs(c) <= b.hw + (m or 0)
end

-- How far (m) game point (gx, gy) is from the Service in boards (the way in's point), or nil.
function M.toIn(gx, gy)
  if not (P and P.phase == 'up') then return nil end
  local q = P.best.layout.stops.inAt
  local x, y = gameToLocal(gx, gy)
  if not (q and x) then return nil end
  return sqrt((x - q[1]) ^ 2 + (y - q[2]) ^ 2)
end

-- Is game point (gx, gy) in the park (its footprint grown by m)?
function M.carInside(gx, gy, m)
  if not (P and P.phase == 'up' and P.best) then return false end
  local x, y = gameToLocal(gx, gy)
  if not x then return false end
  if P.best.poly and sp.inPoly(P.best.poly, x, y) then return true end
  return P.best.rect ~= nil and sp.inside(P.best.rect, x, y, -(m or 0))
end

-- The car's distance (m) from the park's point.
local function carDist()
  local p = carGame()
  if not (p and P) then return nil end
  local x, y = gameToLocal(p.x, p.y)
  if not x then return nil end
  return sqrt(x * x + y * y), p
end

-- (the gather: the map round the point; the buildings asked of BeamNG.Earth first)
local function startGather()
  P.phase, P.t = 'gather', 0
  P.buildings, P.parks = nil, nil
  local me = P
  do
    local id, why = earth.buildings(P.place.lat, P.place.lon, { radius = M.WORLD_R, limit = 200 }, function(r)
      -- (this park's own answer, while it still waits: each answer whole, a later one replacing an earlier)
      if P ~= me or P.phase ~= 'gather' then return end
      P.buildings, P.parks = {}, {}
      for _, b in ipairs(r.buildings or {}) do
        local poly = {}
        for _, q in ipairs(b.outline or {}) do
          local lat, lon = q.lat or q[1], q.lon or q[2]
          if lat and lon then
            local x, y = P.frame.toLocal(lat, lon)
            poly[#poly + 1] = { x, y }
          end
        end
        if #poly >= 3 then P.buildings[#P.buildings + 1] = poly end
      end
      for _, pl in ipairs(r.places or {}) do
        if type(pl.category) == 'string' and pl.category:find('park') and not pl.category:find('parking') then
          local x, y = P.frame.toLocal(pl.lat, pl.lon)
          P.parks[#P.parks + 1] = { x = x, y = y }
        end
      end
      if not r.pending then P.gotBuildings = true end
    end)
    if not id then say('W', 'no buildings for the park (' .. tostring(why) .. ')') P.gotBuildings = true end
  end
end

local function world(z0)
  local nodes = mapNodes() or {}
  local roads = M.roadsFrom(nodes, gameToLocal, M.WORLD_R)
  local w = {
    roads = roads,
    stalls = stallsNear(M.WORLD_R),
    buildings = P.buildings or {},
    trees = treesNear(M.WORLD_R, z0),
    parks = P.parks or {},
    hints = P.hints,
    pointW = 1,
    ground = function(x, y)
      local gx, gy = toGameXY(x, y)
      if not gx then return nil end
      local z, found = groundAt(gx, gy, z0)
      return found and z or nil
    end,
  }
  if P.place.area then w.area = P.place.area end
  return w
end

local function startGen(z0)
  local w = world(z0)
  say('I', string.format('%s: %d road pieces, %d lot stalls, %d buildings, %d trees round it', P.key, #w.roads,
    #w.stalls, #w.buildings, #w.trees))
  P.z0 = z0
  P.co = coroutine.create(function() return sp.generate(w, P.opts) end)
  P.phase, P.t, P.genS = 'gen', 0, 0
end

local function stepGen(dt)
  sp.SLICE_S = M.SLICE_S
  sp.sliceFrom = os.clock()
  local t0 = os.clock()
  local ok, best = coroutine.resume(P.co)
  sp.SLICE_S = nil
  P.genS = P.genS + (os.clock() - t0)
  P.t = P.t + (dt or 0)
  if not ok then
    say('E', 'the park could not be worked out: ' .. tostring(best))
    P.phase, P.co = 'none', nil
    return
  end
  if coroutine.status(P.co) == 'dead' then
    P.co = nil
    if not best then
      say('I', P.key .. ': nowhere round it fits a park (the single board and tent instead)')
      P.phase = 'none'
      return
    end
    if not (best.layout and best.layout.stops and best.layout.stops.bay) then
      -- (no bay to stop in: done the old way, at the point, with no park round it)
      say('I', P.key .. ': its layout has no bay (the single board and tent instead)')
      P.phase = 'none'
      return
    end
    P.best = best
    say('I', string.format('%s: a %s %s, %.1f s of work over %.1f s', P.key, P.purpose, tostring(best.kind),
      P.genS, P.t))
    P.phase, P.spawnI, P.spawnList = 'spawn', 1, nil
  elseif P.t > M.GEN_MAX_S then
    say('W', P.key .. ': the park took too long to work out (the single board and tent instead)')
    P.phase, P.co = 'none', nil
  end
end

-- (the things to put down, in game coordinates once: props, lanes, cars)
local function spawnList()
  local L = P.best.layout
  local list = {}
  local pr, cars = M.propsOf(L)
  for _, s in ipairs(M.surfacesOf(L)) do list[#list + 1] = { what = 'surface', s = s } end
  for _, o in ipairs(pr) do list[#list + 1] = { what = 'prop', o = o } end
  local n = 0
  -- (still copies: put down with the props, and again with them after a world shift)
  local shape = not P.carsQueued and carShape.path()
  if shape then
    for _, c in ipairs(M.scatter(cars, M.SHOW_CARS)) do
      n = n + 1
      list[#list + 1] = { what = 'still', c = c, n = n, shape = shape }
    end
    return list
  end
  if P.carsQueued then return list end      -- (put down again after a world shift: the cars are there)
  for _, c in ipairs(M.scatter(cars, M.SHOW_CARS)) do
    n = n + 1
    list[#list + 1] = { what = 'car', c = c, n = n }
  end
  return list
end

local function decal(s, z0)
  local ax, ay = toGameXY(s.x0, s.y0)
  local bx, by = toGameXY(s.x1, s.y1)
  if not (ax and bx) then return nil end
  local r = createObject('DecalRoad')
  r:setField('material', 0, s.material)
  r:setField('textureLength', 0, '10')
  r:setField('renderPriority', 0, tostring(s.priority or 20))
  r:setField('drivability', 0, '-1')
  r:setField('improvedSpline', 0, 'false')
  r:setField('overObjects', 0, 'false')
  r:setField('decalBias', 0, '0.1')
  r.canSave = false
  r:registerObject('')
  local g = props._group()
  if g then g:addObject(r) end
  -- (nodes every few metres, each on the ground, so the strip lies on a slope)
  local l = sqrt((bx - ax) ^ 2 + (by - ay) ^ 2)
  local k = max(1, floor(l / 4))
  for i = 0, k do
    local x, y = ax + (bx - ax) * i / k, ay + (by - ay) * i / k
    r:insertNodeNoRegen(vec3(x, y, groundAt(x, y, z0)), s.w, -1)
  end
  r:regenerate()
  return r:getId()
end

local function parkCar(c, n, z0)
  local veh = getPlayerVehicle and getPlayerVehicle(0)
  local cv = rawget(_G, 'core_vehicles')
  if not (veh and cv and cv.spawnNewVehicle) then return nil end
  local gx, gy = toGameXY(c.x, c.y)
  if not gx then return nil end
  local dx, dy = dirToGame(c.x, c.y, c.dx, c.dy)
  local z = groundAt(gx, gy, z0)
  local model = veh.getJBeamFilename and veh:getJBeamFilename() or veh.JBeam
  local config = veh.partConfig
  local name = M.CAR_NAME .. n
  local old = scenetree.findObject(name)
  if old then pcall(function() old:delete() end) end
  local made = cv.spawnNewVehicle(model, { config = config, pos = vec3(gx, gy, z + 0.3),
    rot = quatFromDir(vec3(dx, dy, 0), vec3(0, 0, 1)), autoEnterVehicle = false, vehicleName = name, cling = true })
  if not made then return nil end
  pcall(function() made:queueLuaCommand('controller.setFreeze(1)') end)
  return made:getID()
end

-- (a still copy of the player's car: front -Y in its model, so turned to face the place's way)
local function stillCar(e, gx, gy)
  local c = e.c
  local dx, dy = dirToGame(c.x, c.y, c.dx, c.dy)
  local id = props._makeObj(e.shape, gx, gy, groundAt(gx, gy, P.z0), props._yawQuat(-dx, -dy))
  local o = id and scenetree.findObjectById and scenetree.findObjectById(id)
  if o then
    local col = M.CAR_COLORS[(e.n - 1) % #M.CAR_COLORS + 1]
    pcall(function() o:setField('instanceColor', 0, col) end)
  end
  return id
end

-- (one car of the queue, clear of the player's car; false: not put down)
local function spawnCar(e)
  local ok, id = pcall(function()
    local me = carGame()
    local gx, gy = toGameXY(e.c.x, e.c.y)
    if not gx then return nil end
    if me and (gx - me.x) ^ 2 + (gy - me.y) ^ 2 < M.CLEAR_CAR_M ^ 2 then
      -- (the player's car on its place: tried again after the others, a few times)
      e.tries = (e.tries or 0) + 1
      if e.tries <= 30 then P.carQ[#P.carQ + 1] = e end
      return nil
    end
    return parkCar(e.c, e.n, P.z0)
  end)
  if ok and id then P.cars[#P.cars + 1] = id
  elseif not ok then say('W', 'a parked car could not be put down (' .. tostring(id) .. ')') end
end

-- The park put down, SPAWN_PER_FRAME objects a frame; once its boards, tents and lanes are down it is 'up', and its
-- parked cars follow one at a time (stepCars). After a world shift only the objects are put down again: the cars
-- moved with the world.
local function stepSpawn()
  if not P.spawnList then
    local p = carGame()
    P.z0 = p and p.z or P.z0 or 0
    P.spawnList, P.spawnI = spawnList(), 1
    local la, lo = earth.anchor()
    P.anchor = la and { la, lo } or nil
    P.sawRebase, P.propQ = nil, nil
  end
  local me = carGame()
  local done = 0
  while P.spawnI <= #P.spawnList and done < M.SPAWN_PER_FRAME do
    local e = P.spawnList[P.spawnI]
    P.spawnI = P.spawnI + 1
    if e.what == 'car' then
      if not P.carsQueued then
        P.carsQueued = true
        P.carQ = {}
      end
      P.carQ[#P.carQ + 1] = e
    else
      local ok, id = pcall(function()
        if e.what == 'surface' then return decal(e.s, P.z0) end
        local o = e.o or e.c
        local gx, gy = toGameXY(o.x, o.y)
        if not gx then return nil end
        -- (nothing put down on the player's car: tried again with the parked cars, once it has moved off)
        local clear = e.what == 'still' and M.CLEAR_CAR_M or M.CLEAR_PROP_M
        if me and (gx - me.x) ^ 2 + (gy - me.y) ^ 2 < clear ^ 2 then
          P.propQ = P.propQ or {}
          P.propQ[#P.propQ + 1] = e
          return nil
        end
        if e.what == 'still' then return stillCar(e, gx, gy) end
        local dx, dy = dirToGame(o.x, o.y, o.dx, o.dy)
        local z = groundAt(gx, gy, P.z0)
        return props._makeObj(props.SHAPES[o.shape], gx, gy, z, props._yawQuat(dx, dy))
      end)
      if ok and id then P.objs[#P.objs + 1] = id
      elseif not ok then say('W', 'a park object could not be put down (' .. tostring(id) .. ')') end
      done = done + 1
    end
  end
  if P.spawnI > #P.spawnList then
    P.phase = 'up'
    say('I', string.format('%s put down: %d objects, %d parked cars to come', P.key, #P.objs, P.carQ and #P.carQ or 0))
  end
end

local function stepCars(dt)
  if P.left or earth.rebasing() then return end
  -- (a tent or board left out for the player's car: put down once the car is clear of it)
  if P.propQ and #P.propQ > 0 then
    local me = carGame()
    local keep = {}
    for _, e in ipairs(P.propQ) do
      local o = e.o or e.c
      local gx, gy = toGameXY(o.x, o.y)
      local clear = e.what == 'still' and M.CLEAR_CAR_M or M.CLEAR_PROP_M
      if gx and not (me and (gx - me.x) ^ 2 + (gy - me.y) ^ 2 < clear ^ 2) then
        local ok, id = pcall(function()
          if e.what == 'still' then return stillCar(e, gx, gy) end
          local dx, dy = dirToGame(o.x, o.y, o.dx, o.dy)
          return props._makeObj(props.SHAPES[o.shape], gx, gy, groundAt(gx, gy, P.z0), props._yawQuat(dx, dy))
        end)
        if ok and id then P.objs[#P.objs + 1] = id end
      else
        keep[#keep + 1] = e
      end
    end
    P.propQ = keep
  end
  if not (P.carQ and #P.carQ > 0) then return end
  P.carT = (P.carT or 0) - (dt or 0)
  if P.carT > 0 then return end
  P.carT = M.CAR_EVERY_S
  spawnCar(table.remove(P.carQ, 1))
end

local function removeAll(keepCars)
  if not P then return end
  local function del(id)
    local o = scenetree.findObjectById and scenetree.findObjectById(id)
    if o then pcall(function() o:delete() end) end
  end
  for _, id in ipairs(P.objs or {}) do del(id) end
  P.objs = {}
  if not keepCars then
    for _, id in ipairs(P.cars or {}) do del(id) end
    P.cars, P.carQ = {}, nil
  end
end

-- Every frame (rallyRun.update).
function M.update(dt)
  if not P then return end
  P.anchorNow = nil
  if earth.rebasing() then P.sawRebase = true end
  -- (left before it was down: nothing more worked out or put down)
  if P.left and P.phase ~= 'up' and P.phase ~= 'none' and not P.wasUp then
    say('I', P.key .. ': left before it was down, dropped')
    M.clear()
    return
  end
  if P.phase == 'wait' then
    if not earth.ready() then return end
    local d, p = carDist()
    if d and d <= M.GATHER_M then
      P.zCar = p.z
      startGather()
    end
  elseif P.phase == 'gather' then
    P.t = P.t + (dt or 0)
    if P.gotBuildings or P.t > M.BUILDINGS_WAIT_S then
      local ok, why = pcall(startGen, P.zCar or 0)
      if not ok then
        say('E', 'the map round the park could not be read: ' .. tostring(why))
        P.phase = 'none'
      end
    end
  elseif P.phase == 'gen' then
    stepGen(dt)
  elseif P.phase == 'spawn' or P.phase == 'up' then
    if P.phase == 'spawn' then stepSpawn() else P.wasUp = true stepCars(dt) end
    -- (the world's origin moved: the same park put down again in the new frame. A rebase moved the parked cars with
    -- it; a teleport moved only the player's, so they go and come again. A frame with no origin to read -- no car
    -- for a moment -- is no move)
    local la, lo = earth.anchor()
    if la and not P.anchor and P.phase == 'up' then P.anchor, P.sawRebase = { la, lo }, nil end
    if P.anchor and la and (la ~= P.anchor[1] or lo ~= P.anchor[2]) and not earth.rebasing() then
      say('I', P.key .. ': the world moved, put down again')
      local kept = P.sawRebase == true
      removeAll(kept)
      if not kept then P.carsQueued = nil end
      P.phase, P.spawnList, P.anchor, P.sawRebase = 'spawn', nil, nil, nil
      return
    end
  end
  if P.left and (P.phase == 'up' or P.phase == 'none' or P.wasUp) then
    local d = carDist()
    if d and d > M.DROP_M then
      say('I', P.key .. ': left behind, taken away')
      M.clear()
    end
  end
end

-- The car has left the stop: taken away once it is far enough (the boards stay in its mirrors).
function M.leave() if P then P.left = true end end

function M.clear()
  if not P then return end
  removeAll()
  P = nil
end

-- (a Lua reload: the props' group goes with props.sweep; the parked cars by their names)
function M.sweep()
  for n = 1, M.MAX_CAR_NAMES do
    local o = scenetree.findObject and scenetree.findObject(M.CAR_NAME .. n)
    if o then pcall(function() o:delete() end) end
  end
end

M._state = function() return P end
return M
