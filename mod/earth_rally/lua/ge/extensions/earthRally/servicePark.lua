-- earthRally/servicePark: where a rally's service park goes near its point, and how it is laid out there (plan:
-- https://claude.ai/artifact/1YcUP11vAah99K6eVcjewa, mock-up docs/mockups-service-park/service-park.html).
--
-- Pure: no game calls. The game (later: rallyRun / props) and the offline sample tool (tools/service_park_samples.py)
-- both hand it a `world` of what is round the point, in metres from the point (x east, y north):
--   world.roads    { { pts = { {x, y}, ... }, half = m (half the carriageway), class = 'residential', subclass } }
--   world.stalls   { { x, y, heading } }   parking-lot stalls (BeamNG.Earth gives them to the game's parked cars;
--                                          heading: the way a parked car faces, degrees anticlockwise from +x)
--   world.lots     { { {x, y}, ... } }     lot outlines, where something has them (the offline tool, tests)
--   world.buildings { { {x, y}, ... } }    footprints
--   world.trees    { { x, y } }
--   world.water    { { {x, y}, ... } }     (optional)
--   world.parks    { { x, y } }            named parks round the point (places), a small bonus near them
--   world.ground   function(x, y) -> z or nil
--   world.area     { {x, y}, ... }         the organiser's own area (rally file `Area:`), when there is one
-- M.generate(world) tries four kinds of spot and keeps the best that passes every check:
--   area   the organiser's area;  lot   a parking lot;  yard   open ground beside a road (a field, a park, a
--   school's grounds);  street   a quiet, straight stretch of road with the tents on its verge.
-- It returns { kind, score, rect, layout, candidates } (rect: the park's footprint; layout: every prop and the three
-- places the car stops), or nil and the candidates when nothing fits.
local M = {}

M.VERSION = 1
M.RADIUS_M = 300            -- the park's centre at most this far from the point (Aidan's default, 2026-12-02)
-- a yard or lot park: L along the road side, W into it
M.L_PREF, M.W_PREF = 56, 26
M.L_MIN, M.W_MIN = 38, 18
M.SLOT_M = 8                -- one crew's place along a row: a tent of two 3 x 3 gazebos and a gap
M.TENT_W, M.TENT_D = 6, 3   -- two stock 3 x 3 gazebos side by side
M.BAY_W, M.BAY_D = 3.5, 6   -- the box the car stops in: in front of its tent, along the lane (side on)
M.END_M = 5                 -- the in / out lane's leg this far in from each short side
M.BACK_M = 2                -- the tents' backs this far in from the far side
M.LANE_CLEAR_M = 4          -- the lane this far in front of the bays
M.ROAD_GAP_M = 3            -- a yard's road side this far beyond the road's edge
M.STATION_M = 12            -- yard candidates every this many metres along the roads
-- a street park: along the road, the tents on the right-hand verge (cars parallel under them)
M.STREET_L = 90
M.STREET_DEV_M = 4          -- the road within this of a straight line over the whole length
M.STREET_STATION_M = 10
-- checks
M.MAX_TREES = { area = 8, lot = 4, yard = 4, street = 3 }
M.MAX_SLOPE = 0.06          -- the ground under the footprint: its plane's slope at most this (6 %) ...
M.MAX_BUMP_M = 1.0          -- ... and no point further than this above or below that plane
M.LOT_ACCESS_M = 60         -- a lot's road side this near a road the GPS can drive
M.MIN_STALLS = 6            -- a lot from stalls: at least this many
M.STALL_LINK_M = 13         -- stalls this close are one lot (two rows facing across an aisle: 5 + 6.5 m)
M.STALL_W, M.STALL_D = 2.5, 5.0
M.PAVED_M = 6.5             -- a lot's ground: within this of a stall's centre (half an aisle plus a stall)
M.PAVED_SHARE = 0.85        -- a park in a lot: at least this share of its ground paved (not the grass round it)
-- the cost of each kind of spot, in metres of distance from the point (lower wins)
M.KIND_COST = { area = -1000, lot = 0, yard = 120, street = 240 }   -- (the organiser's area whenever it fits)
M.PARK_BONUS_M = 40         -- a yard within PARK_NEAR_M of a named park
M.PARK_NEAR_M = 80
M.SMALL_COST = 30           -- a park at its smaller size
M.TREE_COST = 6
M.SLOPE_COST = 4            -- per % of slope
-- road classes: never a street park, nor a yard's road
M.BIG_ROADS = { motorway = true, trunk = true, primary = true }
M.NOT_ROADS = { footway = true, cycleway = true, path = true, pedestrian = true, steps = true, bridleway = true,
  sidewalk = true, crosswalk = true, track = false }
M.LOT_ROADS = { parking_aisle = true }        -- inside a lot: not a road crossing it
M.LOT_THROUGH = { service = true }            -- a service road through a lot is its aisle (the game's road map has no
                                              -- aisles: BeamNG.Earth leaves parking aisles and driveways out of it)
-- whole lots
M.STALLS_PER_CREW = 3       -- a crew's place: three stalls side by side (7.5 m), the car nose in under its tent
M.ROW_GAP_M = 3.5           -- stalls this close along a row are one run
M.MIN_CREWS = 6             -- a lot with fewer clear places is too small
M.ENTRANCE_M = 12           -- (no driveways on the map) a road this near the outline (beyond its edge) is a way in
M.ENTRANCE_STEP_M = 4
M.ENTRANCE_MERGE_M = 20     -- crossings this close are one entrance
M.SEPARATE_M = 25           -- the way out a separate entrance only this far from the way in; else one control
-- parc exposé: a line of rally cars, as many as the rally's field there (opts.cars)
M.CAR_SLOT_M = 3.0          -- a car's place along a line, side by side
M.MIN_CARS = 6
M.SHORT_W = 15              -- a parc exposé's score: per car of the field it has no room for
M.SHORT_W_ORGANISED = 2     -- the same on a lot the organisers' points are in: theirs first, the roomier of theirs
M.SHORT_W_SERVICE = 15      -- a service park's: per crew of the field it has no room for
M.PARC_STREET_MAX_M = 300   -- a parc exposé's street at most this long
M.PARC_KERB_M = 0.5          -- a parc exposé's cars nose to the kerb, their middle this far beyond the road's edge
M.CROSS_ALLOW = 1.3          -- a parc exposé's street this much longer than its cars need, for the cross streets
M.CROSS_CLEAR_M = 10        -- a parc exposé's cars this far either side of a cross street
M.FIELD_DEFAULT = 40        -- (no field given)
M.BOARD_CLEAR_M = 9          -- crews' places this far from the time control boards
M.WARN_OUT_M = 15            -- the yellow before Service out this far back along the way out
M.WARN_OUT_MIN_M = 10        -- and no nearer the boards than this, as the crow flies
M.WARN_M = 25               -- the yellow warning this far before the way in
M.MAX_LOT_SLOPE = 0.08
M.MAX_LOT_BUMP_M = 1.5
M.HINT_HIT_M = 25           -- an organiser's point this near a lot is in it
-- a lot's score: metres from the site, less these
M.ROAD_W = 15                    -- per rank of the road its way in joins
M.HINT_W = 80                    -- per organiser's point in it (the stop's own one too)
M.POINT_W = 0.5                  -- the stop's own point: it says where, roughly; its controls say exactly
M.GEOCODED_W = 0.3               -- a point only geocoded from its address: a guess at the place
M.ROAD_RANK = { motorway = 0, trunk = 4, primary = 4, secondary = 3, tertiary = 2, residential = 1, unclassified = 1,
  living_street = 1, service = 0, track = 0 }
-- the stop's purpose: a service park, or a parc exposé (cars on show, no tents: an overnight's or a day's start)
M.PARC_TYPES = { parc_expose = true, parc_ferme = true, ceremonial_start = true, podium = true }
M.SERVICE_TYPES = { service = true, remote_service = true, flexi_service = true, regroup = true, refuel = true }
M.PARC_BIG_ROADS = { motorway = true, trunk = true }   -- a parc exposé may take a town's main street
M.KIND_COST_PARC = { area = -1000, street = 0, lot = 40, yard = 120 }   -- (a line of cars: a street first)
M.MAX_CANDIDATES = 600      -- kept for a look at what was tried (the best and every kind's best first)

------------------------------------------------------------------------------------------ geometry

local sqrt, abs, min, max, floor = math.sqrt, math.abs, math.min, math.max, math.floor

-- (the game: M.generate run in a coroutine, a frame's share at a time. M.SLICE_S set by the caller (parkSite.lua):
-- every few hundred steps the work looks at the clock, and past the slice since M.sliceFrom it yields; offline, out
-- of a coroutine or with no slice, it never does)
M.SLICE_S = nil
M.sliceFrom = 0
local tickN = 0
local clockNow = os.clock
local function tick()
  if not M.SLICE_S then return end
  tickN = tickN + 1
  if tickN < 200 then return end
  tickN = 0
  if not coroutine.running() then return end
  if clockNow() - M.sliceFrom >= M.SLICE_S then coroutine.yield() end
end
M._tick = tick

local function len(x, y) return sqrt(x * x + y * y) end

-- A rectangle: centre (cx, cy), u its long axis (unit), v = (-uy, ux) across it, half sizes hl (along u), hw (along v).
local function rect(cx, cy, ux, uy, hl, hw)
  return { cx = cx, cy = cy, ux = ux, uy = uy, hl = hl, hw = hw }
end
M.rect = rect
-- a point of the rectangle's own frame (a along u, b along v) in world metres
local function at(r, a, b) return r.cx + r.ux * a - r.uy * b, r.cy + r.uy * a + r.ux * b end
M.at = at
-- a world point in the rectangle's frame
local function local_(r, x, y)
  local dx, dy = x - r.cx, y - r.cy
  return dx * r.ux + dy * r.uy, -dx * r.uy + dy * r.ux
end
local function inside(r, x, y, m)
  local a, b = local_(r, x, y)
  m = m or 0
  return abs(a) <= r.hl - m and abs(b) <= r.hw - m
end
M.inside = inside
function M.corners(r)
  local out = {}
  for _, s in ipairs({ { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } }) do
    local x, y = at(r, s[1] * r.hl, s[2] * r.hw)
    out[#out + 1] = { x, y }
  end
  return out
end

-- does segment p-q cross the rectangle shrunk by m (Liang-Barsky in its frame)?
local function segHits(r, px, py, qx, qy, m)
  local a0, b0 = local_(r, px, py)
  local a1, b1 = local_(r, qx, qy)
  local hl, hw = r.hl - (m or 0), r.hw - (m or 0)
  if hl <= 0 or hw <= 0 then return false end
  local t0, t1 = 0, 1
  local da, db = a1 - a0, b1 - b0
  for _, e in ipairs({ { -da, a0 + hl }, { da, hl - a0 }, { -db, b0 + hw }, { db, hw - b0 } }) do
    local p, q = e[1], e[2]
    if p == 0 then
      if q < 0 then return false end
    else
      local t = q / p
      if p < 0 then if t > t1 then return false elseif t > t0 then t0 = t end
      else if t < t0 then return false elseif t < t1 then t1 = t end end
    end
  end
  return true
end
M._segHits = segHits

local function inPoly(poly, x, y)
  local c = false
  local n = #poly
  local j = n
  for i = 1, n do
    local xi, yi, xj, yj = poly[i][1], poly[i][2], poly[j][1], poly[j][2]
    if (yi > y) ~= (yj > y) and x < (xj - xi) * (y - yi) / (yj - yi) + xi then c = not c end
    j = i
  end
  return c
end
M.inPoly = inPoly

-- does a polygon (a footprint, water) touch the rectangle shrunk by m?
local function polyHits(r, poly, m)
  tick()
  local n = #poly
  if n < 3 then return false end
  for i = 1, n do
    local p, q = poly[i], poly[i % n + 1]
    if segHits(r, p[1], p[2], q[1], q[2], m) then return true end
  end
  return inPoly(poly, r.cx, r.cy)
end
M._polyHits = polyHits

local function bboxOf(pts)
  local x0, y0, x1, y1 = math.huge, math.huge, -math.huge, -math.huge
  for _, p in ipairs(pts) do
    local x, y = p[1] or p.x, p[2] or p.y
    if x < x0 then x0 = x end
    if x > x1 then x1 = x end
    if y < y0 then y0 = y end
    if y > y1 then y1 = y end
  end
  return x0, y0, x1, y1
end

-- A grid of buckets for things looked up by place (footprints, trees, road pieces).
local CELL = 40
local function grid() return { cells = {} } end
local function key(i, j) return i * 100003 + j end
local REACH = 1200          -- (nothing further than this from the point is looked up: a lake's outline can be huge)
local function gridAdd(g, x0, y0, x1, y1, item)
  x0, y0, x1, y1 = max(x0, -REACH), max(y0, -REACH), min(x1, REACH), min(y1, REACH)
  if x0 > x1 or y0 > y1 then return end
  for i = floor(x0 / CELL), floor(x1 / CELL) do
    for j = floor(y0 / CELL), floor(y1 / CELL) do
      local k = key(i, j)
      local c = g.cells[k]
      if not c then c = {} g.cells[k] = c end
      c[#c + 1] = item
    end
  end
end
-- each item whose box may meet the rectangle's, once
local function gridNear(g, r, pad)
  local cs = M.corners(r)
  local x0, y0, x1, y1 = bboxOf(cs)
  pad = pad or 0
  tick()
  local seen, out = {}, {}
  for i = floor((x0 - pad) / CELL), floor((x1 + pad) / CELL) do
    for j = floor((y0 - pad) / CELL), floor((y1 + pad) / CELL) do
      local c = g.cells[key(i, j)]
      if c then
        for _, it in ipairs(c) do
          if not seen[it] then seen[it] = true out[#out + 1] = it end
        end
      end
    end
  end
  return out
end

-- The smallest rectangle round a set of points (their hull, its edges' directions tried): cx, cy, ux, uy, hl, hw,
-- the long side along u.
local function hull(pts)
  local p = {}
  for _, q in ipairs(pts) do p[#p + 1] = { q[1] or q.x, q[2] or q.y } end
  table.sort(p, function(a, b) return a[1] < b[1] or (a[1] == b[1] and a[2] < b[2]) end)
  if #p < 3 then return p end
  local function cross(o, a, b) return (a[1] - o[1]) * (b[2] - o[2]) - (a[2] - o[2]) * (b[1] - o[1]) end
  local lo, up = {}, {}
  for _, q in ipairs(p) do
    while #lo >= 2 and cross(lo[#lo - 1], lo[#lo], q) <= 0 do lo[#lo] = nil end
    lo[#lo + 1] = q
  end
  for i = #p, 1, -1 do
    local q = p[i]
    while #up >= 2 and cross(up[#up - 1], up[#up], q) <= 0 do up[#up] = nil end
    up[#up + 1] = q
  end
  lo[#lo] = nil
  up[#up] = nil
  for _, q in ipairs(up) do lo[#lo + 1] = q end
  return lo
end
function M.minRect(pts)
  local h = hull(pts)
  if #h < 3 then return nil end
  local best
  for i = 1, #h do
    local a, b = h[i], h[i % #h + 1]
    local ux, uy = b[1] - a[1], b[2] - a[2]
    local l = len(ux, uy)
    if l > 1e-6 then
      ux, uy = ux / l, uy / l
      local a0, a1, b0, b1 = math.huge, -math.huge, math.huge, -math.huge
      for _, q in ipairs(h) do
        local s, t = q[1] * ux + q[2] * uy, -q[1] * uy + q[2] * ux
        a0, a1, b0, b1 = min(a0, s), max(a1, s), min(b0, t), max(b1, t)
      end
      local area = (a1 - a0) * (b1 - b0)
      if not best or area < best.area - 1e-9 then
        local ca, cb = (a0 + a1) / 2, (b0 + b1) / 2
        best = { area = area, cx = ca * ux - cb * uy, cy = ca * uy + cb * ux, ux = ux, uy = uy,
                 hl = (a1 - a0) / 2, hw = (b1 - b0) / 2 }
      end
    end
  end
  if best.hw > best.hl then        -- (the long side along u)
    best.ux, best.uy, best.hl, best.hw = -best.uy, best.ux, best.hw, best.hl
  end
  return rect(best.cx, best.cy, best.ux, best.uy, best.hl, best.hw)
end

------------------------------------------------------------------------------------------ lots from stalls

-- BeamNG.Earth's lot stalls grouped into lots: stalls within STALL_LINK_M of each other are one lot. Each lot's
-- rectangle is its stalls' smallest rectangle grown by half a stall on every side (the stalls' own corners), its
-- long side along u. Returns { { rect, n } }, the biggest first.
function M.lotsFromStalls(stalls)
  local n = #(stalls or {})
  if n == 0 then return {} end
  local parent = {}
  for i = 1, n do parent[i] = i end
  local function find(i)
    while parent[i] ~= i do parent[i] = parent[parent[i]] i = parent[i] end
    return i
  end
  local g = {}
  local L = M.STALL_LINK_M
  for i, s in ipairs(stalls) do
    local k = key(floor(s.x / L), floor(s.y / L))
    g[k] = g[k] or {}
    table.insert(g[k], i)
  end
  for i, s in ipairs(stalls) do
    local ci, cj = floor(s.x / L), floor(s.y / L)
    for di = -1, 1 do
      for dj = -1, 1 do
        for _, j in ipairs(g[key(ci + di, cj + dj)] or {}) do
          if j > i then
            local t = stalls[j]
            if (s.x - t.x) ^ 2 + (s.y - t.y) ^ 2 <= L * L then parent[find(i)] = find(j) end
          end
        end
      end
    end
  end
  local groups, order = {}, {}
  for i = 1, n do
    local r = find(i)
    if not groups[r] then groups[r] = {} order[#order + 1] = r end
    table.insert(groups[r], stalls[i])
  end
  local out = {}
  for _, r in ipairs(order) do
    local ss = groups[r]
    if #ss >= M.MIN_STALLS then
      -- every stall's four corners, so the rectangle covers the stalls themselves
      local pts = {}
      for _, s in ipairs(ss) do
        local h = math.rad(s.heading or 0)
        local fx, fy = math.cos(h), math.sin(h)        -- the car's nose
        local sx, sy = -fy, fx
        for _, c in ipairs({ { 1, 1 }, { 1, -1 }, { -1, -1 }, { -1, 1 } }) do
          pts[#pts + 1] = { s.x + fx * c[1] * M.STALL_D / 2 + sx * c[2] * M.STALL_W / 2,
                            s.y + fy * c[1] * M.STALL_D / 2 + sy * c[2] * M.STALL_W / 2 }
        end
      end
      local rr = M.minRect(pts)
      if rr then out[#out + 1] = { rect = rr, n = #ss, stalls = ss } end
    end
  end
  table.sort(out, function(a, b) return a.n > b.n end)
  return out
end

------------------------------------------------------------------------------------------ the world, indexed

local function prepare(world)
  local W = { raw = world, roads = {}, roadGrid = grid(), bGrid = grid(), tGrid = grid(), wGrid = grid() }
  for _, rd in ipairs(world.roads or {}) do
    local cls = rd.class or 'unknown'
    if not M.NOT_ROADS[cls] and not M.NOT_ROADS[rd.subclass or ''] then
      local pts = rd.pts
      for i = 1, #pts - 1 do
        local a, b = pts[i], pts[i + 1]
        local piece = { a[1], a[2], b[1], b[2], road = rd }
        gridAdd(W.roadGrid, min(a[1], b[1]), min(a[2], b[2]), max(a[1], b[1]), max(a[2], b[2]), piece)
      end
      W.roads[#W.roads + 1] = rd
    end
  end
  for _, poly in ipairs(world.buildings or {}) do
    local x0, y0, x1, y1 = bboxOf(poly)
    gridAdd(W.bGrid, x0, y0, x1, y1, poly)
  end
  -- (water by its edges: a lake's outline can have thousands of points, too many to test whole for every footprint)
  W.waters = {}
  for _, poly in ipairs(world.water or {}) do
    local n = #poly
    if n >= 3 then
      local x0, y0, x1, y1 = bboxOf(poly)
      W.waters[#W.waters + 1] = { poly = poly, x0 = x0, y0 = y0, x1 = x1, y1 = y1 }
      for i = 1, n do
        local a, b = poly[i], poly[i % n + 1]
        gridAdd(W.wGrid, min(a[1], b[1]), min(a[2], b[2]), max(a[1], b[1]), max(a[2], b[2]), { a[1], a[2], b[1], b[2] })
      end
    end
  end
  for _, t in ipairs(world.trees or {}) do
    local x, y = t[1] or t.x, t[2] or t.y
    gridAdd(W.tGrid, x, y, x, y, { x, y })
  end
  W.sGrid, W.paved = grid(), {}
  -- (the ways into lots: every way where the map has driveways, else the roads)
  W.accessGrid = grid()
  for _, rd in ipairs(world.access or world.roads or {}) do
    if not M.NOT_ROADS[rd.class or ''] and not M.NOT_ROADS[rd.subclass or ''] then
      local pts = rd.pts
      for i = 1, #pts - 1 do
        local a, b = pts[i], pts[i + 1]
        gridAdd(W.accessGrid, min(a[1], b[1]), min(a[2], b[2]), max(a[1], b[1]), max(a[2], b[2]), { a[1], a[2], b[1], b[2], way = rd })
      end
    end
  end
  for _, st in ipairs(world.stalls or {}) do gridAdd(W.sGrid, st.x, st.y, st.x, st.y, { st.x, st.y }) end
  return W
end

-- the nearest point of a drivable road (not a lot's aisle, not a big road when noBig) to (x, y): d, x, y, road
local function nearestRoad(W, x, y, reach, noBig)
  local r = rect(x, y, 1, 0, reach, reach)
  local best, bx, by, brd, tx, ty = math.huge
  for _, p in ipairs(gridNear(W.roadGrid, r, 0)) do
    local rd = p.road
    if not M.LOT_ROADS[rd.subclass or ''] and not (noBig and M.BIG_ROADS[rd.class or '']) then
      local ax, ay, qx, qy = p[1], p[2], p[3], p[4]
      local dx, dy = qx - ax, qy - ay
      local l2 = dx * dx + dy * dy
      local t = l2 > 0 and max(0, min(1, ((x - ax) * dx + (y - ay) * dy) / l2)) or 0
      local px, py = ax + dx * t, ay + dy * t
      local d = len(px - x, py - y)
      if d < best then
        local l = sqrt(l2)
        best, bx, by, brd = d, px, py, rd
        if l > 0 then tx, ty = dx / l, dy / l end
      end
    end
  end
  return best, bx, by, brd, tx, ty
end
M._nearestRoad = function(world, x, y, reach) return nearestRoad(prepare(world), x, y, reach or 100) end

------------------------------------------------------------------------------------------ the checks

-- The share of r's ground that is a lot's: points every 4 m over r, each on the lot's outline (poly) or, from stalls,
-- within PAVED_M of one (the rectangle round a lot's stalls takes in the grass round an L or a curved lot)
local function pavedShare(W, r, poly)
  local na, nb = max(1, floor(2 * r.hl / 4)), max(1, floor(2 * r.hw / 4))
  local on, n = 0, 0
  for i = 0, na do
    for j = 0, nb do
      local x, y = at(r, -r.hl + 2 * r.hl * i / na, -r.hw + 2 * r.hw * j / nb)
      local ok = false
      if poly then
        ok = inPoly(poly, x, y)
      else
        -- (remembered to the metre: the windows slide by whole steps, so their points come round again)
        local k = key(floor(x + 0.5), floor(y + 0.5))
        local v = W.paved[k]
        if v == nil then
          local P = M.PAVED_M
          v = false
          for _, s in ipairs(gridNear(W.sGrid, rect(x, y, 1, 0, P, P), 0)) do
            if (s[1] - x) ^ 2 + (s[2] - y) ^ 2 <= P * P then v = true break end
          end
          W.paved[k] = v
        end
        ok = v
      end
      if ok then on = on + 1 end
      n = n + 1
    end
  end
  return on / n
end
M._pavedShare = function(world, r, poly) return pavedShare(prepare(world), r, poly) end


-- the ground under r: the plane through a 5 x 3 grid of samples, its slope and the worst point off it. nil when
-- flat enough, else why; and the slope
local function groundOf(W, r, maxSlope, maxBump)
  local ground = W.raw.ground
  local slope = 0
  if ground then
    local pts, sum, n = {}, 0, 0
    for i = -2, 2 do
      for j = -1, 1 do
        local a, b = i / 2 * r.hl * 0.95, j * r.hw * 0.9
        local x, y = at(r, a, b)
        local z = ground(x, y)
        if z then pts[#pts + 1] = { a, b, z } sum = sum + z n = n + 1 end
      end
    end
    if n == 15 then
      local mean = sum / n
      local saz, sbz, saa, sbb = 0, 0, 0, 0
      for _, p in ipairs(pts) do
        saz, sbz = saz + p[1] * (p[3] - mean), sbz + p[2] * (p[3] - mean)
        saa, sbb = saa + p[1] * p[1], sbb + p[2] * p[2]
      end
      local ga, gb = saz / saa, sbz / sbb
      slope = sqrt(ga * ga + gb * gb)
      local bump = 0
      for _, p in ipairs(pts) do bump = max(bump, abs(p[3] - (mean + ga * p[1] + gb * p[2]))) end
      if slope > maxSlope then return string.format('not flat (%.0f %% slope)', slope * 100), slope end
      if bump > maxBump then return string.format('not flat (%.1f m bump)', bump), slope end
    end
  end
  return nil, slope
end

-- Every check on a footprint r: nil when it passes, else why not. Also its tree count and slope (a fraction)
-- for the score.
-- opts.ignoreRoad: the road it stands beside (a street park stands on it); opts.lot: inside a lot (its aisles are not
-- roads crossing it).
local function check(W, r, kind, opts)
  opts = opts or {}
  local d = len(r.cx, r.cy)
  if d > M.RADIUS_M then return 'too far from the point', 0, 0 end
  local box = opts.box or r
  for _, poly in ipairs(gridNear(W.bGrid, box, 0)) do
    if polyHits(box, poly, 0.3) then return 'a building in the way', 0, 0 end
  end
  for _, e in ipairs(gridNear(W.wGrid, box, 0)) do
    if segHits(box, e[1], e[2], e[3], e[4], 0) then return 'water', 0, 0 end
  end
  for _, wt in ipairs(W.waters) do
    if box.cx >= wt.x0 and box.cx <= wt.x1 and box.cy >= wt.y0 and box.cy <= wt.y1 and inPoly(wt.poly, box.cx, box.cy) then
      return 'water', 0, 0
    end
  end
  if kind ~= 'street' then
    for _, p in ipairs(gridNear(W.roadGrid, box, 0)) do
      local rd = p.road
      if rd ~= opts.ignoreRoad and not (opts.ignore and opts.ignore[rd]) and not (opts.lot and (M.LOT_ROADS[rd.subclass or ''] or M.LOT_THROUGH[rd.class or '']))
        and segHits(box, p[1], p[2], p[3], p[4], 1.0) then
        return 'a road crosses it', 0, 0
      end
    end
  end
  local trees = 0
  for _, t in ipairs(gridNear(W.tGrid, box, 0)) do
    if inside(box, t[1], t[2]) then trees = trees + 1 end
  end
  if trees > (opts.maxTrees or M.MAX_TREES[kind] or 4) then return string.format('%d trees', trees), trees, 0 end
  local why, slope = groundOf(W, r, M.MAX_SLOPE, M.MAX_BUMP_M)
  if why then return why, trees, slope end
  return nil, trees, slope
end
M._check = function(world, r, kind, opts) return check(prepare(world), r, kind, opts) end


------------------------------------------------------------------------------------------ the layouts

-- Everything a yard / lot / area park puts down, in its rectangle (road side at b = -hw, so +v leads in):
--   items { { kind, x, y, dx, dy, own } }: tcWarnIn, tcIn (2), tent (own: yours), bay, tcWarnOut, tcOut (2)
--   lane { {x, y} ... } the one-way route, from the road at the entrance to the road at the exit
--   stops: inAt (between the Service in boards), bay (your box: a rect), outAt (between the Service out boards)
local function yardLayout(r, entryRoad, exitRoad, purpose, cars, flip)
  local hl, hw = r.hl, r.hw
  local items, blocks = {}, {}
  -- (flip: the same yard mirrored end for end, in at the other end; its road side stays)
  local f = flip and -1 or 1
  local at0 = at
  local function at(r_, a, b) return at0(r_, f * a, b) end
  local function put(kind, a, b, da, db, extra)
    local x, y = at(r, a, b)
    local dx, dy = r.ux * da * f - r.uy * db, r.uy * da * f + r.ux * db
    local it = { kind = kind, x = x, y = y, dx = dx, dy = dy }
    for k, v in pairs(extra or {}) do it[k] = v end
    items[#items + 1] = it
    return it
  end
  local aIn, aOut = -hl + M.END_M, hl - M.END_M
  local bayFront = hw - M.BACK_M - M.BAY_D
  local bLane = bayFront - M.LANE_CLEAR_M
  -- Service in: a board either side of the lane's leg in, facing the way in
  put('tcIn', aIn - 3.5, -hw + 4, 0, 1)
  put('tcIn', aIn + 3.5, -hw + 4, 0, 1)
  -- Service out: either side of the leg out, facing out (the boards are read on the way out)
  put('tcOut', aOut - 3.5, -hw + 4, 0, -1)
  put('tcOut', aOut + 3.5, -hw + 4, 0, -1)
  -- the yellow warning before Service out, on the lane
  put('tcWarnOut', aOut - 16, bLane + 3.5, 1, 0)
  -- the slots: the far row, and the near row (between the lane and the road) where there is room
  local parc = purpose == 'parc'
  local step = parc and M.CAR_SLOT_M or M.SLOT_M
  local bw = parc and (M.CAR_SLOT_M / 2 - 0.2) or (M.TENT_W / 2 + 0.5)
  local a0, a1 = aIn + 6, aOut - 6
  local n = floor((a1 - a0) / step) + 1
  if parc then n = max(1, min(n, cars)) end
  local left = parc and (cars - n) or math.huge     -- (a parc exposé's cars for the near row)
  local span = (n - 1) * step
  local first = (a0 + a1) / 2 - span / 2
  local mine = floor((n + 1) / 2)
  local stops = {}
  for i = 1, n do
    local a = first + (i - 1) * step
    local own = i == mine
    if purpose == 'parc' then
      put('car', a, bayFront + M.BAY_D / 2, 0, 1, { own = own })
    else
      put('tent', a, hw - M.BACK_M - M.TENT_D / 2, 0, -1, { own = own })
    end
    if not own then
      local x, y = at(r, a, bayFront + M.BAY_D / 2)
      blocks[#blocks + 1] = rect(x, y, r.ux, r.uy, bw, M.BAY_D / 2)
    end
    if own then
      -- (your stop: in the lane in front of your place, along it, so you drive straight in and on out)
      local bx, by = at(r, a, bLane)
      stops.bay = rect(bx, by, r.ux, r.uy, M.BAY_D / 2, M.BAY_W / 2)
      put('bay', a, bLane, 1, 0, { inLane = true })
    end
  end
  local nearBack = -hw + M.BACK_M
  if (bLane - M.LANE_CLEAR_M) - (nearBack + M.BAY_D) >= 0 then
    for i = 1, n do
      local a = first + (i - 1) * step
      -- (clear of the in / out boards' corners)
      if a - bw > aIn + 5 and a + bw < aOut - 5 and left > 0 then
        left = left - 1
        if purpose == 'parc' then
          put('car', a, nearBack + M.BAY_D / 2, 0, -1, { own = false, near = true })
        else
          put('tent', a, nearBack + M.TENT_D / 2, 0, 1, { own = false, near = true })
        end
        local x, y = at(r, a, nearBack + M.BAY_D / 2)
        blocks[#blocks + 1] = rect(x, y, r.ux, r.uy, bw, M.BAY_D / 2)
      end
    end
  end
  local lane = {}
  local function lp(a, b) local x, y = at(r, a, b) lane[#lane + 1] = { x, y } end
  if entryRoad then lane[#lane + 1] = { entryRoad[1], entryRoad[2] } end
  lp(aIn, -hw)
  lp(aIn, bLane)
  lp(aOut, bLane)
  lp(aOut, -hw)
  if exitRoad then lane[#lane + 1] = { exitRoad[1], exitRoad[2] } end
  -- the yellow warning before Service in: on the road, ~25 m before the entrance (or at the side's corner)
  local wx, wy
  if entryRoad and exitRoad then
    local ex, ey = entryRoad[1] - exitRoad[1], entryRoad[2] - exitRoad[2]
    local l = len(ex, ey)
    if l > 1 then wx, wy = entryRoad[1] + ex / l * 25, entryRoad[2] + ey / l * 25 end
  end
  if not wx then wx, wy = at(r, aIn - 12, -hw - 2) end
  items[#items + 1] = { kind = 'tcWarnIn', x = wx, y = wy, dx = r.ux * f, dy = r.uy * f }
  stops.inAt = { at(r, aIn, -hw + 4) }
  stops.outAt = { at(r, aOut, -hw + 4) }
  return { items = items, lane = lane, stops = stops, slots = n, blocks = blocks,
    ends = entryRoad and exitRoad and { entryRoad, exitRoad } or nil }
end
M._yardLayout = yardLayout

-- A street park: r centred on the road, u the driving way, the tents on the right (b < 0). half: the road's half
-- width there.
-- A parc exposé's street: how many sides of it take cars nose to the kerb and still leave PARC_LANE_M between their
-- tails to drive down (each car's tail PARC_INTRUDE_M onto the road): 2, 1 (the right) or 0 (too narrow), and the
-- middle of the lane left (b)
M.CAR_L, M.CAR_W = 4.4, 1.9
M.PARC_LANE_M = 3.6
M.PARC_INTRUDE_M = M.CAR_L / 2 - M.PARC_KERB_M
local function parcSides(half)
  if 2 * (half - M.PARC_INTRUDE_M) >= M.PARC_LANE_M then return 2, 0 end
  if 2 * half - M.PARC_INTRUDE_M >= M.PARC_LANE_M then return 1, M.PARC_INTRUDE_M / 2 end
  return 0, 0
end
M.parcSides = parcSides

-- the in and out controls along the street: 8 m in from its ends, and clear of a cross street
local function parcEnds(hl, gaps)
  local aIn, aOut = -hl + 8, hl - 8
  for _ = 1, 3 do
    for _, g in ipairs(gaps or {}) do
      if abs(aIn - g.a) < M.CROSS_CLEAR_M then aIn = g.a + M.CROSS_CLEAR_M end
      if abs(aOut - g.a) < M.CROSS_CLEAR_M then aOut = g.a - M.CROSS_CLEAR_M end
    end
  end
  return aIn, aOut
end

-- (the places along one side (-1 right, 1 left), less those by a cross street on that side; gaps { a, s }: where
-- along, and the side (0: it crosses the street))
local function parcPlaces(hl, gaps, side)
  local aIn, aOut = parcEnds(hl, gaps)
  local a0, a1 = aIn + 6, aOut - 6
  local out = {}
  local a = a0
  while a <= a1 + 1e-6 do
    local ok = true
    for _, g in ipairs(gaps or {}) do
      if (g.s == 0 or g.s == side) and abs(a - g.a) < M.CROSS_CLEAR_M then ok = false break end
    end
    if ok then out[#out + 1] = a end
    a = a + M.CAR_SLOT_M
  end
  return out
end
M.parcStreetCapacity = function(hl, gaps, half)
  local n = parcSides(half or 3.5)
  return (n >= 1 and #parcPlaces(hl, gaps, -1) or 0) + (n == 2 and #parcPlaces(hl, gaps, 1) or 0)
end

-- a car's footprint, its nose (dx, dy)
local function carRect(x, y, dx, dy) return rect(x, y, dx, dy, M.CAR_L / 2, M.CAR_W / 2) end

-- A parc exposé on a street: the field's cars nose to the kerb along the verges (both, where the street is wide
-- enough to drive down between them, else the right), each place clear of trees and buildings. Yours is a stop in the
-- lane at the end of the right-hand line, so you drive straight in, stop, and drive on out.
local function parcStreetLayout(r, half, cars, gaps, W)
  local hl = r.hl
  local items, stops, blocks = {}, {}, {}
  local function put(kind, a, b, da, db, extra)
    local x, y = at(r, a, b)
    local it = { kind = kind, x = x, y = y, dx = r.ux * da - r.uy * db, dy = r.uy * da + r.ux * db }
    for k, v in pairs(extra or {}) do it[k] = v end
    items[#items + 1] = it
    return it
  end
  local sides, laneB = parcSides(half)
  local aIn, aOut = parcEnds(hl, gaps)
  put('tcWarnIn', aIn - M.WARN_M, -(half + 0.5), 1, 0)
  put('tcIn', aIn, -(half + 0.5), 1, 0)
  put('tcIn', aIn, half + 0.5, 1, 0)
  put('tcOut', aOut, -(half + 0.5), 1, 0)
  put('tcOut', aOut, half + 0.5, 1, 0)
  -- (a place is clear when no tree or building stands on its car)
  local function clear(cr)
    if not W then return true end
    local grown = rect(cr.cx, cr.cy, cr.ux, cr.uy, cr.hl + 0.3, cr.hw + 0.3)
    for _, t in ipairs(gridNear(W.tGrid, grown, 1)) do
      if inside(grown, t[1], t[2], -M.TREE_R_M) then return false end
    end
    for _, poly in ipairs(gridNear(W.bGrid, grown, 0)) do
      if inPoly(poly, cr.cx, cr.cy) then return false end
      for _, q in ipairs(M.corners(grown)) do if inPoly(poly, q[1], q[2]) then return false end end
    end
    return true
  end
  local cb = half + M.PARC_KERB_M
  -- every clear place, right side first, from the way in
  local free = { [-1] = {}, [1] = {} }
  for _, side in ipairs(sides == 2 and { -1, 1 } or sides == 1 and { -1 } or {}) do
    for _, a in ipairs(parcPlaces(hl, gaps, side)) do
      local x, y = at(r, a, side * cb)
      local dx, dy = -r.uy * side, r.ux * side
      local cr = carRect(x, y, dx, dy)
      if clear(cr) then free[side][#free[side] + 1] = { a = a, x = x, y = y, dx = dx, dy = dy, cr = cr } end
    end
  end
  -- the field shared between the sides, each line in the middle of the street, yours last on the right
  local total = #free[-1] + #free[1]
  local want = min(cars, total)
  local nR = min(#free[-1], math.ceil(want / 2))
  local nL = min(#free[1], want - nR)
  nR = min(#free[-1], want - nL)
  local placed, lastR = 0, nil
  for _, side in ipairs({ -1, 1 }) do
    local list = free[side]
    local n = side == -1 and nR or nL
    local skip = floor((#list - n) / 2)
    for i = 1, n do
      local q = list[skip + i]
      local own = side == -1 and i == n
      if own then
        lastR = q
      else
        items[#items + 1] = { kind = 'car', x = q.x, y = q.y, dx = q.dx, dy = q.dy, street = true }
        blocks[#blocks + 1] = q.cr
      end
      placed = placed + 1
    end
  end
  -- your stop: in the lane beside your place (the last on the right), along the street
  local ownA = lastR and lastR.a or (aIn + aOut) / 2
  local bx, by = at(r, ownA, laneB)
  stops.bay = rect(bx, by, r.ux, r.uy, M.BAY_D / 2, M.BAY_W / 2)
  put('bay', ownA, laneB, 1, 0, { street = true, inLane = true })
  if lastR then
    items[#items + 1] = { kind = 'car', x = lastR.x, y = lastR.y, dx = lastR.dx, dy = lastR.dy, street = true, own = true,
      empty = true }
  end
  local lane = {}
  local function lp(a, b) local x, y = at(r, a, b) lane[#lane + 1] = { x, y } end
  lp(-hl - 20, laneB)
  lp(hl + 20, laneB)
  stops.inAt = { at(r, aIn, laneB) }
  stops.outAt = { at(r, aOut, laneB) }
  return { items = items, lane = lane, stops = stops, slots = placed, blocks = blocks, sides = sides,
    ends = { { at(r, -hl - 4, laneB) }, { at(r, hl + 4, laneB) } } }
end

local function streetLayout(r, half, purpose)
  local hl = r.hl
  local items = {}
  local function put(kind, a, b, da, db, extra)
    local x, y = at(r, a, b)
    local it = { kind = kind, x = x, y = y, dx = r.ux * da - r.uy * db, dy = r.uy * da + r.ux * db }
    for k, v in pairs(extra or {}) do it[k] = v end
    items[#items + 1] = it
  end
  local aIn, aOut = -hl + 8, hl - 8
  put('tcWarnIn', aIn - 25, -(half + 0.5), 1, 0)
  put('tcIn', aIn, -(half + 0.5), 1, 0)
  put('tcIn', aIn, half + 0.5, 1, 0)
  put('tcWarnOut', aOut - 25, -(half + 0.5), 1, 0)
  put('tcOut', aOut, -(half + 0.5), 1, 0)
  put('tcOut', aOut, half + 0.5, 1, 0)
  local a0, a1 = aIn + 12, aOut - 28                -- (the slots end before the warning board out)
  local step = M.TENT_W + 3
  local n = floor((a1 - a0) / step) + 1
  local first = (a0 + a1) / 2 - (n - 1) * step / 2
  local mine = floor((n + 1) / 2)
  local stops = {}
  local tb = -(half + 1 + M.TENT_D / 2)
  for i = 1, n do
    local a = first + (i - 1) * step
    local own = i == mine
    if purpose == 'parc' then
      put('car', a, -(half + 1), 1, 0, { own = own, street = true })
    else
      put('tent', a, tb, 0, 1, { own = own, street = true })     -- (open to the street)
    end
    if own then
      local bx, by = at(r, a, tb)
      stops.bay = rect(bx, by, r.ux, r.uy, M.BAY_D / 2, M.BAY_W / 2)
      put('bay', a, tb, 1, 0, { street = true })
    end
  end
  local lane = {}
  local function lp(a, b) local x, y = at(r, a, b) lane[#lane + 1] = { x, y } end
  lp(-hl - 20, -half / 2)
  lp(hl + 20, -half / 2)
  stops.inAt = { at(r, aIn, -half / 2) }
  stops.outAt = { at(r, aOut, -half / 2) }
  return { items = items, lane = lane, stops = stops, slots = n,
    ends = { { at(r, -hl - 4, -half / 2) }, { at(r, hl + 4, -half / 2) } } }
end

------------------------------------------------------------------------------------------ the candidates

local function add(cands, c) cands[#cands + 1] = c end
local gridPlan, fieldSize       -- (the service grid's: below)

-- a service park's grid keeps its lanes and pitches off trees: a few clumps on its ground are no reason not to use it
M.MAX_TREES_GRID = 15
local function gridTrees(W) return W.purpose ~= 'parc' and M.MAX_TREES_GRID or nil end

-- the sizes a yard or a lot's window is tried at, in order: a service park first at the size its whole field needs
local function sizesFor(W)
  local out = {}
  if W.purpose ~= 'parc' then
    local fs = fieldSize(W.cars or M.FIELD_DEFAULT)
    if fs and fs[1] > M.L_PREF then out[1] = { fs[1], fs[2], false } end
  end
  out[#out + 1] = { M.L_PREF, M.W_PREF, false }
  out[#out + 1] = { M.L_MIN, M.W_MIN, true }
  return out
end

-- a service park's grid in its frame: its crews; nil, or why it has none
local function gridFor(W, c, area)
  if W.purpose == 'parc' then return nil end
  c.grid = gridPlan(W, c.rect, area, 'fixed')
  c.crews, c.capacity = c.grid.count, c.grid.count
  if c.grid.count == 0 then
    return (c.trees or 0) > (M.MAX_TREES[c.kind] or 4) and 'no room among the trees' or 'too small'
  end
  if c.grid.count < M.MIN_CREWS then return string.format('too small (%d crews)', c.grid.count) end
end

-- a lot or an area's rectangle: the park's window inside it, at the preferred size or else the smallest, slid over
-- the lot every WINDOW_STEP_M both ways and turned either way round (its road side the long side nearer a road);
-- the one passing every check nearest the point is kept (or, when none passes, the nearest that failed, to show why)
M.WINDOW_STEP_M = 4
M.OWN_CORNER_COST = 40      -- your pitch the first past a corner: this much further, as it were (a hairpin into the bay)
M.WINDOW_GRID_TRIES = 5     -- a service park's windows whose grid is tried, nearest first
local function windowIn(W, R, kind, cands, poly)
  if 2 * R.hl < M.L_MIN or 2 * R.hw < M.W_MIN then
    add(cands, { kind = kind, lot = R, rect = R, why = string.format('too small (%.0f x %.0f m)', 2 * R.hl, 2 * R.hw),
      trees = 0, slope = 0 })
    return
  end
  local best, failed, passing = nil, nil, {}
  for _, size in ipairs(sizesFor(W)) do
    tick()
    local L, Wd = min(2 * R.hl, size[1]), min(2 * R.hw, size[2])
    local small = size[3] or L < M.L_PREF or Wd < M.W_PREF
    local sa, sb = R.hl - L / 2, R.hw - Wd / 2
    local na, nb = floor(sa * 2 / M.WINDOW_STEP_M), floor(sb * 2 / M.WINDOW_STEP_M)
    for ia = 0, na do
      for ib = 0, nb do
        local a = na > 0 and -sa + ia * 2 * sa / na or 0
        local b = nb > 0 and -sb + ib * 2 * sb / nb or 0
        local cx, cy = at(R, a, b)
        for _, s in ipairs({ 1, -1 }) do
          local r = rect(cx, cy, R.ux * s, R.uy * s, L / 2, Wd / 2)
          local c = { kind = kind, rect = r, lot = R, small = small }
          local mx, my = at(r, 0, -r.hw)
          local d = nearestRoad(W, mx, my, M.LOT_ACCESS_M + 40, false)
          if d > M.LOT_ACCESS_M then
            c.why, c.trees, c.slope = 'no road to it', 0, 0
          else
            c.why, c.trees, c.slope = check(W, r, kind, { lot = true, maxTrees = gridTrees(W) })
            -- (last: the slowest check)
            if not c.why and kind == 'lot' and pavedShare(W, r, poly) < M.PAVED_SHARE then c.why = 'off the lot' end
          end
          c.dist = len(cx, cy) + d * 0.25
          if not c.why then
            passing[#passing + 1] = c
          elseif not failed or c.dist < failed.dist then
            failed = c
          end
        end
      end
    end
    -- (the nearest that passes; a service park's the nearest of the first few whose grid holds crews)
    table.sort(passing, function(p, q) return p.dist + p.trees * M.TREE_COST < q.dist + q.trees * M.TREE_COST end)
    for i, c in ipairs(passing) do
      if W.purpose == 'parc' then best = c break end
      if i > M.WINDOW_GRID_TRIES then break end
      local why = gridFor(W, c, kind == 'lot' and poly or nil)
      if not why then best = c break end
      c.why = why
      if not failed or c.dist < failed.dist then failed = c end
    end
    passing = {}
    if best then break end                      -- (the smaller size only where the bigger fits nowhere)
  end
  local c = best or failed
  if best then
    local r = c.rect
    local ax, ay = at(r, -r.hl + M.END_M, -r.hw)
    local bx, by = at(r, r.hl - M.END_M, -r.hw)
    local _, ex, ey = nearestRoad(W, ax, ay, M.LOT_ACCESS_M + 40, false)
    local _, xx, xy = nearestRoad(W, bx, by, M.LOT_ACCESS_M + 40, false)
    c.entry, c.exit = ex and { ex, ey }, xx and { xx, xy }
  end
  add(cands, c)
end

-- open ground beside the roads within reach: a footprint on each side of the road every STATION_M
local function yards(W, cands)
  local reach = M.RADIUS_M + M.L_PREF
  local sizes = sizesFor(W)
  for _, rd in ipairs(W.roads) do
    local cls = rd.class or ''
    if not M.BIG_ROADS[cls] and not M.LOT_ROADS[rd.subclass or ''] and (rd.subclass or '') ~= 'driveway' then
      local pts = rd.pts
      local carry = 0
      for i = 1, #pts - 1 do
        tick()
        local ax, ay, bx, by = pts[i][1], pts[i][2], pts[i + 1][1], pts[i + 1][2]
        local dx, dy = bx - ax, by - ay
        local l = len(dx, dy)
        if l > 1e-6 then
          dx, dy = dx / l, dy / l
          local t = carry
          while t < l do
            local px, py = ax + dx * t, ay + dy * t
            if len(px, py) <= reach then
              for _, s in ipairs({ 1, -1 }) do
                local nx, ny = -dy * s, dx * s          -- into the yard
                local ux, uy = ny, -nx                  -- so that (-uy, ux) = (nx, ny)
                for _, size in ipairs(sizes) do
                  local off = (rd.half or 3) + M.ROAD_GAP_M + size[2] / 2
                  local r = rect(px + nx * off, py + ny * off, ux, uy, size[1] / 2, size[2] / 2)
                  local c = { kind = 'yard', rect = r, small = size[3], road = rd }
                  local why, trees, slope = check(W, r, 'yard', { maxTrees = gridTrees(W) })
                  c.why, c.trees, c.slope = why, trees, slope
                  if not why then c.why = gridFor(W, c) why = c.why end
                  if not why then
                    c.entry = { at(r, -r.hl + M.END_M, -r.hw - M.ROAD_GAP_M - (rd.half or 3)) }
                    c.exit = { at(r, r.hl - M.END_M, -r.hw - M.ROAD_GAP_M - (rd.half or 3)) }
                    add(cands, c)
                    break                               -- (the smaller size only where the bigger fails)
                  end
                  if size[3] then add(cands, c) end
                end
              end
            end
            t = t + M.STATION_M
          end
          carry = t - l
        end
      end
    end
  end
end

-- a straight, quiet stretch of road, STREET_L long, centred every STREET_STATION_M
-- The map's roads end at every junction; a street runs on through them: each road joined to the next of its class
-- that carries straight on (within CHAIN_TURN_DEG), as one, its pieces in parts
M.CHAIN_TURN_DEG = 20
local function chainsOf(roads)
  local function k(p) return floor(p[1] * 2 + 0.5) .. ',' .. floor(p[2] * 2 + 0.5) end
  local at_ = {}
  for _, rd in ipairs(roads) do
    if #rd.pts >= 2 then
      for _, e in ipairs({ k(rd.pts[1]), k(rd.pts[#rd.pts]) }) do
        at_[e] = at_[e] or {}
        table.insert(at_[e], rd)
      end
    end
  end
  local cosMax = math.cos(math.rad(M.CHAIN_TURN_DEG))
  local used, out = {}, {}
  -- the road carrying on from the end of pts (heading out along its last piece)
  local function next_(pts, cls)
    local a, b = pts[#pts - 1], pts[#pts]
    local dx, dy = b[1] - a[1], b[2] - a[2]
    local l = max(1e-6, len(dx, dy))
    local best, bestCos, flip
    for _, rd in ipairs(at_[k(b)] or {}) do
      if not used[rd] and (rd.class or '') == cls then
        local q = rd.pts
        local rev = k(q[#q]) == k(b) and k(q[1]) ~= k(b)
        local p0, p1 = q[1], q[2]
        if rev then p0, p1 = q[#q], q[#q - 1] end
        local ex, ey = p1[1] - p0[1], p1[2] - p0[2]
        local c = (dx * ex + dy * ey) / (l * max(1e-6, len(ex, ey)))
        if c >= cosMax and (not bestCos or c > bestCos) then best, bestCos, flip = rd, c, rev end
      end
    end
    return best, flip
  end
  for _, rd in ipairs(roads) do
    if not used[rd] and #rd.pts >= 2 then
      used[rd] = true
      local pts, parts = {}, { [rd] = true }
      for _, p in ipairs(rd.pts) do pts[#pts + 1] = p end
      for _, dir in ipairs({ 1, -1 }) do
        if dir == -1 then
          local rev = {}
          for i = #pts, 1, -1 do rev[#rev + 1] = pts[i] end
          pts = rev
        end
        while true do
          local nx_, flip = next_(pts, rd.class or '')
          if not nx_ then break end
          used[nx_] = true
          parts[nx_] = true
          local q = nx_.pts
          if flip then for i = #q - 1, 1, -1 do pts[#pts + 1] = q[i] end
          else for i = 2, #q do pts[#pts + 1] = q[i] end end
        end
      end
      local n = 0
      for _ in pairs(parts) do n = n + 1 end
      out[#out + 1] = n > 1 and { pts = pts, class = rd.class, subclass = rd.subclass, half = rd.half, parts = parts } or rd
    end
  end
  return out
end
M._chainsOf = chainsOf

local function streets(W, cands)
  local big = W.purpose == 'parc' and M.PARC_BIG_ROADS or M.BIG_ROADS
  W.chains = W.chains or chainsOf(W.roads)
  for _, rd in ipairs(W.chains) do
    tick()
    local cls = rd.class or ''
    if not big[cls] and not M.LOT_ROADS[rd.subclass or ''] and (rd.subclass or '') ~= 'driveway' then
      local pts = rd.pts
      -- distance along the road at each point
      local acc = { 0 }
      for i = 2, #pts do acc[i] = acc[i - 1] + len(pts[i][1] - pts[i - 1][1], pts[i][2] - pts[i - 1][2]) end
      local total = acc[#pts]
      local function pointAt(s)
        for i = 2, #pts do
          if acc[i] >= s then
            local f = (s - acc[i - 1]) / max(1e-9, acc[i] - acc[i - 1])
            return pts[i - 1][1] + (pts[i][1] - pts[i - 1][1]) * f, pts[i - 1][2] + (pts[i][2] - pts[i - 1][2]) * f
          end
        end
        return pts[#pts][1], pts[#pts][2]
      end
      local hl = M.STREET_L / 2
      if W.purpose == 'parc' then
        -- (long enough for the whole field nose to the kerb both sides, where the road runs that far)
        local sides = max(1, parcSides(rd.half or 3))
        local need = (math.ceil(W.cars / sides) * M.CAR_SLOT_M + 28) * M.CROSS_ALLOW   -- (room lost by cross streets)
        hl = min(M.PARC_STREET_MAX_M, max(M.STREET_L, need, 0)) / 2
        if 2 * hl > total then hl = max(M.STREET_L / 2, total / 2 - 1) end
      end
      local s = hl
      while s <= total - hl do
        local x0, y0 = pointAt(s - hl)
        local x1, y1 = pointAt(s + hl)
        local cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
        if len(cx, cy) <= M.RADIUS_M + hl then
          local ux, uy = x1 - x0, y1 - y0
          local l = len(ux, uy)
          ux, uy = ux / l, uy / l
          -- straight: every point of the stretch within STREET_DEV_M of the chord
          tick()
          local dev = 0
          for k = 0, 10 do
            local px, py = pointAt(s - hl + k * 2 * hl / 10)
            dev = max(dev, abs(-(px - cx) * uy + (py - cy) * ux))
          end
          for _, dir in ipairs({ 1, -1 }) do
            local r = rect(cx, cy, ux * dir, uy * dir, hl, (rd.half or 3) + 1 + M.TENT_D + 1)
            local c = { kind = 'street', rect = r, road = rd }
            if dev > M.STREET_DEV_M then
              c.why, c.trees, c.slope = 'not straight', 0, 0
            else
              -- the tents' strip on the right-hand verge is what must be clear
              local half = rd.half or 3
              local strips = {}
              if W.purpose == 'parc' then
                -- (a parc exposé: the cars' strips on the verges it takes, none where it is too narrow to drive down)
                local sides = parcSides(half)
                if sides == 0 then c.why = 'too narrow' end
                for _, side in ipairs(sides == 2 and { -1, 1 } or sides == 1 and { -1 } or {}) do
                  local bx, by = at(r, 0, side * (half + M.PARC_KERB_M))
                  strips[#strips + 1] = rect(bx, by, r.ux, r.uy, hl - 14, 2.3)
                end
                c.parcHl = hl
              else
                local bx, by = at(r, 0, -(half + 1 + M.TENT_D / 2))
                strips[1] = rect(bx, by, r.ux, r.uy, hl - 20, M.TENT_D / 2 + 0.5)
              end
              for _, strip in ipairs(strips) do
                if not c.why then
                  c.why, c.trees, c.slope = check(W, r, 'street', { box = strip, ignoreRoad = rd, ignore = rd.parts })
                end
                if not c.why then
                  -- no other road may cross the strip (a junction in the middle of the tents); a parc exposé's line
                  -- of cars stops short of each cross street instead
                  for _, p in ipairs(gridNear(W.roadGrid, strip, 0)) do
                    if p.road ~= rd and not (rd.parts and rd.parts[p.road]) and segHits(strip, p[1], p[2], p[3], p[4], 0) then
                      if W.purpose ~= 'parc' then c.why = 'a junction in it' break end
                      -- (where it meets the street's middle line, or its end nearest it)
                      local a1, b1 = local_(r, p[1], p[2])
                      local a2, b2 = local_(r, p[3], p[4])
                      local a = (b1 * b2 < 0) and a1 + (a2 - a1) * b1 / (b1 - b2) or (abs(b1) < abs(b2) and a1 or a2)
                      c.gaps = c.gaps or {}
                      c.gaps[#c.gaps + 1] = { a = a, s = (b1 * b2 < 0) and 0 or (b1 < 0 and -1 or 1) }
                    end
                  end
                end
              end
            end
            add(cands, c)
          end
        end
        s = s + M.STREET_STATION_M
      end
    end
  end
end

------------------------------------------------------------------------------------------ whole lots

-- A lot used whole (Aidan, 2026-12-02): every row of stalls becomes crews' places, three stalls to a crew, the car
-- nose in under its tent; in and out by the lot's own entrances, one combined control where it has only one.

-- a world point's distance to a polygon's edge (0 inside it)
-- the distance from (x, y) to the segment a-b, and the nearest point of it
local function segDist(x, y, ax, ay, bx, by)
  local dx, dy = bx - ax, by - ay
  local l2 = dx * dx + dy * dy
  local t = l2 > 0 and max(0, min(1, ((x - ax) * dx + (y - ay) * dy) / l2)) or 0
  local px, py = ax + dx * t, ay + dy * t
  return len(px - x, py - y), px, py
end

-- the distance from (x, y) to the polygon's outline, inside or out
local function edgeDist(poly, x, y)
  local best = math.huge
  local n = #poly
  for i = 1, n do
    local a, b = poly[i], poly[i % n + 1]
    local dx, dy = b[1] - a[1], b[2] - a[2]
    local l2 = dx * dx + dy * dy
    local t = l2 > 0 and max(0, min(1, ((x - a[1]) * dx + (y - a[2]) * dy) / l2)) or 0
    best = min(best, len(a[1] + dx * t - x, a[2] + dy * t - y))
  end
  return best
end

local function polyDist(poly, x, y)
  if inPoly(poly, x, y) then return 0 end
  local best = math.huge
  local n = #poly
  for i = 1, n do
    local a, b = poly[i], poly[i % n + 1]
    local dx, dy = b[1] - a[1], b[2] - a[2]
    local l2 = dx * dx + dy * dy
    local t = l2 > 0 and max(0, min(1, ((x - a[1]) * dx + (y - a[2]) * dy) / l2)) or 0
    best = min(best, len(a[1] + dx * t - x, a[2] + dy * t - y))
  end
  return best
end
M._polyDist = polyDist

-- where segments p-q and r-s cross: x, y, or nil
local function segCross(px, py, qx, qy, rx, ry, sx, sy)
  local d = (qx - px) * (sy - ry) - (qy - py) * (sx - rx)
  if abs(d) < 1e-9 then return nil end
  local t = ((rx - px) * (sy - ry) - (ry - py) * (sx - rx)) / d
  local u = ((rx - px) * (qy - py) - (ry - py) * (qx - px)) / d
  if t < 0 or t > 1 or u < 0 or u > 1 then return nil end
  return px + (qx - px) * t, py + (qy - py) * t
end

------------------------------------------------------------------------------------------ the service grid

-- A service park is laid out like a small town of tents: straight lanes, a row of crews' pitches either side of each
-- (the next lane's pitches backing on to them), and cross streets at both ends of the lanes and every GRID_BLOCK
-- pitches, so every tent stands on a lane and every lane leads to every other. A pitch: the crew's tent at its back,
-- opening onto the lane, their car's bay in front of it. The lanes, cross streets and ways in are the park's own
-- (gravel, or paved in a town) where the ground has none; on a lot they are its aisles, marked out.
M.PITCH_W, M.PITCH_D = 7, 9     -- a crew's pitch: along its lane (a 6 m tent and a metre), back from it (tent and bay)
M.GRID_LANE_W = 6               -- a lane, a cross street, a way in
M.GRID_BLOCK = 6                -- pitches along a lane between two cross streets
M.GRID_BLOCKS_LOT = { 6, 4 }    -- (on a whole lot: either, whichever fits it better)
M.GRID_MAX_L = 220              -- a park on open ground sized to the field: at most this long
M.GRID_TENT_BACK_M = 0.5        -- a tent's back this far in from its pitch's
M.ACCESS_HALF = 3               -- a way in: half its width
M.ACCESS_ALIGN_COST = 40        -- a way in that is not square to the lanes: as bad as this many metres more of it
M.ACCESS_PITCH_COST = 25        -- per pitch a way in runs over
M.LOOP_MAX_M = 250              -- the way on past your tent and round to the way out: at most this much further
M.TOWN_BUILDINGS = 40           -- this many buildings within TOWN_M of the park: in a town, its own ways paved
M.TOWN_M = 200

local function gridModule() return 2 * M.PITCH_D + M.GRID_LANE_W end
local function gridBlockL(per) return per * M.PITCH_W + M.GRID_LANE_W end

-- a park on open ground with room for the whole field (its lanes along the road): { L along it, W into the ground },
-- or nil
fieldSize = function(cars)
  local best
  for k = 1, 4 do
    local nb = math.ceil(cars / (2 * k * M.GRID_BLOCK))
    local L = M.GRID_LANE_W + nb * gridBlockL(M.GRID_BLOCK) + 2 * M.BOARD_ROOM_GRID_M + 1
    local Wd = k * gridModule()
    -- (the squarest: the shortest way round)
    if L <= M.GRID_MAX_L and L >= Wd and (not best or L + Wd < best[1] + best[2]) then best = { L, Wd } end
  end
  return best
end
M._fieldSize = fieldSize

-- the ground a piece of the grid stands on: inside the lot's outline (area) or the frame, clear of buildings, water
-- and trees; a pitch also off any road but the lot's own aisles (a road is crossed by a lane, not built on)
local function gridOk(W, r, area, F, pitch)
  local na = max(1, math.ceil(2 * r.hl / 6))
  local nb = max(1, math.ceil(2 * r.hw / 6))
  for i = 0, na do
    for j = 0, nb do
      -- (a few cm in: a pitch along the lot's edge is on it)
      local x, y = at(r, (-1 + 2 * i / na) * (r.hl - 0.05), (-1 + 2 * j / nb) * (r.hw - 0.05))
      if area then
        if not inPoly(area, x, y) then return false end
      elseif not inside(F, x, y, -0.05) then
        return false
      end
    end
  end
  for _, poly in ipairs(gridNear(W.bGrid, r, 0)) do if polyHits(r, poly, 0.1) then return false end end
  for _, e in ipairs(gridNear(W.wGrid, r, 0)) do if segHits(r, e[1], e[2], e[3], e[4], 0) then return false end end
  for _, t in ipairs(gridNear(W.tGrid, r, 2)) do
    if inside(r, t[1], t[2], pitch and -M.TREE_R_M or -0.5) then return false end
  end
  if pitch then
    for _, p in ipairs(gridNear(W.roadGrid, r, 4)) do
      local rd = p.road
      if not (M.LOT_ROADS[rd.subclass or ''] or M.LOT_THROUGH[rd.class or ''])
        and segHits(r, p[1], p[2], p[3], p[4], -(rd.half or 3)) then
        return false
      end
    end
    -- (off a lot: nor on a driveway the map has)
    if not area then
      for _, p in ipairs(gridNear(W.accessGrid, r, 4)) do
        local rd = p.way
        if rd and not M.LOT_ROADS[rd.subclass or ''] and segHits(r, p[1], p[2], p[3], p[4], -(rd.half or 2.5)) then
          return false
        end
      end
    end
  end
  return true
end

-- A stretch of the grid from the cross street at a0 to the one at a1 (its pitches m0, m1 further off them: room for a
-- way in's boards), cut by more cross streets into as many blocks as give it the most pitches a row (the fewest for
-- as many), each { a0 (its first pitch's start), n (pitches) }
local function spanBlocks(a0, a1, m0, m1, as_, blocks)
  local LW, PW = M.GRID_LANE_W, M.PITCH_W
  local L = a1 - a0 + LW - m0 - m1
  local nb, most = 1, 0
  for n = 1, max(1, math.ceil((L - LW) / gridBlockL(M.GRID_BLOCK))) + 1 do
    local p = min(floor((L - LW * (n + 1)) / (n * PW)), M.GRID_BLOCK + 2)
    if p >= 1 and n * p > most then nb, most = n, n * p end
  end
  local s0, s1 = a0 + m0, a1 - m1              -- (the blocks share this out; the margins on the end ones)
  local step = (s1 - s0) / nb
  for q = 1, nb do
    local c0 = s0 + (q - 1) * step
    if q > 1 then as_[#as_ + 1] = c0 end
    local room = step - LW
    local n = max(0, min(floor(room / PW), M.GRID_BLOCK + 2))
    blocks[#blocks + 1] = { a0 = c0 + LW / 2 + (room - n * PW) / 2, n = n }
  end
  as_[#as_ + 1] = a1
end
M.BOARD_ROOM_GRID_M = 1.5   -- the pitches by a cross street a way in comes along: this much further off it (its boards)

-- The grid's lines in frame F (u along the lanes): bs the lanes' middles across, as the cross streets' along, blocks
-- the pitches between each cross street and the next. 'fixed' (open ground, a window of a lot, the organiser's area,
-- or a lot's own rectangle: the frame is the park, its road side at b = -hw): the first row of pitches backs on to the
-- road side, a cross street at each end and through each of musts (where a way in comes, along), the blocks between
-- sharing the length out; 'lot' (a whole lot): lines over the whole frame from offsets pa, pb, kept where they fall
-- on the lot.
-- (the cross streets of a frame: one at each end and through each of musts, more between as spanBlocks shares out)
local function crossLines(F, musts)
  local LW, PW = M.GRID_LANE_W, M.PITCH_W
  local as_, blocks = {}, {}
  local aL, aR = -F.hl + LW / 2, F.hl - LW / 2
  if aR - aL >= LW + PW then
    -- (one near an end is that end's: a lot's aisle round its edge)
    local ms = {}
    local L0, R0 = aL, aR
    for _, m in ipairs(musts or {}) do
      if m > L0 and m <= L0 + LW + PW then aL = max(aL, m)
      elseif m < R0 and m >= R0 - LW - PW then aR = min(aR, m)
      elseif m > L0 and m < R0 then ms[#ms + 1] = m end
    end
    local cuts = { aL }
    table.sort(ms)
    for _, m in ipairs(ms) do
      if m - cuts[#cuts] >= LW + PW and aR - m >= LW + PW then cuts[#cuts + 1] = m end
    end
    cuts[#cuts + 1] = aR
    as_[1] = aL
    local m = M.BOARD_ROOM_GRID_M
    for q = 2, #cuts do spanBlocks(cuts[q - 1], cuts[q], m, m, as_, blocks) end
  end
  return as_, blocks
end

local function gridLines(F, mode, pa, pb, musts, per)
  local LW, PD = M.GRID_LANE_W, M.PITCH_D
  local MOD = gridModule()
  local bs, as_, blocks = {}, {}, {}
  if mode == 'fixed' then
    local b = -F.hw + PD + LW / 2
    while b + LW / 2 <= F.hw + 1e-6 do bs[#bs + 1] = b b = b + MOD end
    as_, blocks = crossLines(F, musts)
  else
    per = per or M.GRID_BLOCK
    local BL = gridBlockL(per)
    local b = -F.hw - MOD + pb + PD + LW / 2
    while b - LW / 2 - PD < F.hw do bs[#bs + 1] = b b = b + MOD end
    local a = -F.hl - BL + pa + LW / 2
    while a - LW / 2 < F.hl + BL do
      as_[#as_ + 1] = a
      blocks[#blocks + 1] = { a0 = a + LW / 2, n = per }
      a = a + BL
    end
  end
  return { F = F, bs = bs, as = as_, blocks = blocks, mode = mode }
end

local function gid(k, j) return k * 1000 + j end

-- where along lane b (frame F, from a0 to a1) a lane can be: its runs { { a0, a1 } }, on the lot (area) or the
-- frame, clear of buildings, trees and water, found GRID_CELL_M at a time
M.GRID_CELL_M = 2
local function laneRuns(W, F, area, b, a0, a1)
  local LW = M.GRID_LANE_W
  local cx, cy = at(F, (a0 + a1) / 2, b)
  local big = rect(cx, cy, F.ux, F.uy, (a1 - a0) / 2, LW / 2)
  local bl, tl, wl = gridNear(W.bGrid, big, 0), gridNear(W.tGrid, big, 2), gridNear(W.wGrid, big, 0)
  local n = max(1, math.ceil((a1 - a0) / M.GRID_CELL_M))
  local h = (a1 - a0) / n / 2
  local runs, cur = {}, nil
  for i = 0, n - 1 do
    local ca = a0 + (2 * i + 1) * h
    local x, y = at(F, ca, b)
    local r = rect(x, y, F.ux, F.uy, h, LW / 2)
    local ok = true
    for _, q in ipairs({ { -1, -1 }, { 1, -1 }, { 1, 1 }, { -1, 1 } }) do
      local px, py = at(r, q[1] * (h - 0.05), q[2] * (LW / 2 - 0.05))
      if area then ok = inPoly(area, px, py) else ok = inside(F, px, py, -0.05) end
      if not ok then break end
    end
    if ok then
      for _, poly in ipairs(bl) do if polyHits(r, poly, 0.1) then ok = false break end end
    end
    if ok then
      for _, t in ipairs(tl) do if inside(r, t[1], t[2], -0.5) then ok = false break end end
    end
    if ok then
      for _, e in ipairs(wl) do if segHits(r, e[1], e[2], e[3], e[4], 0) then ok = false break end end
    end
    if ok then
      if cur and abs(cur[2] - (ca - h)) < 1e-6 then cur[2] = ca + h
      else cur = { ca - h, ca + h } runs[#runs + 1] = cur end
    end
  end
  return runs
end

-- What of the lines can be built. Each lane where it can be, in runs (a lot's edge or a tree ends one); a node where a
-- cross street meets a lane's run; a cross piece cp[k, j] (cross street j from lane k to k + 1) where it can be; the
-- pitches beside a run that can be. Each run cut at its nodes into segments segs[k] { { u, v, a0, a1, key } } (u, v:
-- the nodes or the run's ends), each pitch on one (seg). Joined up: the part with the most pitches (comp), its count.
local function gridBuild(W, plan, area)
  local F, bs, as_ = plan.F, plan.bs, plan.as
  local LW, PW, PD = M.GRID_LANE_W, M.PITCH_W, M.PITCH_D
  local function R(a, b, ha, hb) local x, y = at(F, a, b) return rect(x, y, F.ux, F.uy, ha, hb) end
  local K, J = #bs, #as_
  local node, cp, segs, runsOf = {}, {}, {}, {}
  local aLo = J > 0 and as_[1] - LW / 2 or 0
  local aHi = J > 0 and as_[J] + LW / 2 or 0
  for k = 1, K do runsOf[k] = J > 1 and laneRuns(W, F, area, bs[k], aLo, aHi) or {} end
  local function runAt(k, a0, a1)
    for ri, run in ipairs(runsOf[k] or {}) do
      if a0 >= run[1] - 1e-6 and a1 <= run[2] + 1e-6 then return ri, run end
    end
  end
  -- (a junction: a cross street line on the run, with a cross street that can be built to a lane beside)
  local junc = {}
  local function junction(k, j)
    local key = gid(k, j)
    if junc[key] == nil then
      junc[key] = K == 1                  -- (a lone lane: its cross street lines are where the ways in meet it)
      for _, m in ipairs({ k - 1, k + 1 }) do
        if m >= 1 and m <= K and runAt(m, as_[j] - LW / 2, as_[j] + LW / 2) then
          local b0, b1 = min(bs[k], bs[m]) + LW / 2, max(bs[k], bs[m]) - LW / 2
          if b1 > b0 and gridOk(W, R(as_[j], (b0 + b1) / 2, LW / 2, (b1 - b0) / 2), area, F, false) then junc[key] = true end
        end
      end
    end
    return junc[key]
  end
  local function onRunJ(run, j) return as_[j] - LW / 2 >= run[1] - 1e-6 and as_[j] + LW / 2 <= run[2] + 1e-6 end
  local function nodeNear(run, a, m, k)
    for j = 1, J do
      if onRunJ(run, j) and abs(as_[j] - a) <= m and junction(k, j) then return true end
    end
  end
  -- A run's end short of a cross street is closed by a cap (a cross street to the lane beside, where it reaches that
  -- far): no lane ends blind. ends[k][ri] { a = { a, id, capped }, b = ... }, caps { { u, v, a, k, m } }, and on each
  -- lane the points the caps meet it at (pts[k][ri])
  local ends, caps, extra = {}, {}, {}
  for k = 1, K do
    ends[k], extra[k] = {}, {}
    for ri, run in ipairs(runsOf[k]) do
      ends[k][ri] = {}
      extra[k][ri] = {}
      if run[2] - run[1] >= 2 * LW then
        for _, side in ipairs({ 'a', 'b' }) do
          local ac = side == 'a' and run[1] + LW / 2 or run[2] - LW / 2
          if not nodeNear(run, ac, LW / 2 + 0.5, k) then
            ends[k][ri][side] = { a = ac, id = 'e' .. k .. '_' .. ri .. side }
          end
        end
      end
    end
  end
  for k = 1, K do
    for ri in ipairs(runsOf[k]) do
      for _, side in ipairs({ 'a', 'b' }) do
        local e = ends[k][ri][side]
        if e and not e.capped then
          for _, m in ipairs({ k - 1, k + 1 }) do
            local rm, mrun = runAt(m, e.a - LW / 2, e.a + LW / 2)
            if rm and not e.capped then
              local b0, b1 = min(bs[k], bs[m]) + LW / 2, max(bs[k], bs[m]) - LW / 2
              if b1 > b0 and gridOk(W, R(e.a, (b0 + b1) / 2, LW / 2, (b1 - b0) / 2), area, F, false) then
                -- (the lane beside: its own end there, else a point on it)
                local v
                for _, sd in ipairs({ 'a', 'b' }) do
                  local o = ends[m][rm][sd]
                  if o and abs(o.a - e.a) <= 1 then v = o.id o.capped = true end
                end
                if not v and not nodeNear(mrun, e.a, LW + 0.5, m) then
                  v = 'c' .. e.id .. '_' .. m
                  table.insert(extra[m][rm], { a = e.a, id = v })
                end
                if v then
                  e.capped = true
                  caps[#caps + 1] = { u = e.id, v = v, a = e.a, k = k, m = m }
                end
              end
            end
          end
        end
      end
    end
  end
  -- each run's points in order (its capped ends, the nodes on it, the caps' points), cut into segments; a segment to
  -- a blind end holds no pitches; no pitch in a cap's column (cols[k])
  local cols = {}
  for k = 1, K do
    segs[k], cols[k] = {}, {}
    for ri, run in ipairs(runsOf[k]) do
      local pts = {}
      for j = 1, J do
        if onRunJ(run, j) and junction(k, j) then
          node[gid(k, j)] = true
          pts[#pts + 1] = { a = as_[j], id = gid(k, j), node = true }
        end
      end
      for _, side in ipairs({ 'a', 'b' }) do
        local e = ends[k][ri][side]
        if e then pts[#pts + 1] = { a = e.a, id = e.id, blind = not e.capped, node = e.capped } cols[k][#cols[k] + 1] = e.a end
      end
      for _, x in ipairs(extra[k][ri]) do pts[#pts + 1] = { a = x.a, id = x.id } cols[k][#cols[k] + 1] = x.a end
      table.sort(pts, function(p, q) return p.a < q.a end)
      for q = 2, #pts do
        local sg = { u = pts[q - 1].id, v = pts[q].id, a0 = pts[q - 1].a, a1 = pts[q].a,
          uNode = pts[q - 1].node, vNode = pts[q].node, key = 'L' .. k .. '_' .. ri .. '_' .. q,
          blind = pts[q - 1].blind or pts[q].blind }
        segs[k][#segs[k] + 1] = sg
      end
    end
  end
  for k = 1, K - 1 do
    for j = 1, J do
      local b0, b1 = bs[k] + LW / 2, bs[k + 1] - LW / 2
      cp[gid(k, j)] = node[gid(k, j)] and node[gid(k + 1, j)]
        and gridOk(W, R(as_[j], (b0 + b1) / 2, LW / 2, (b1 - b0) / 2), area, F, false) or false
    end
  end
  -- (joined up: along the runs and by the cross pieces)
  local parent = {}
  local function find(x)
    while parent[x] and parent[x] ~= x do x = parent[x] end
    return x
  end
  local function union(x, y)
    parent[x] = parent[x] or x
    parent[y] = parent[y] or y
    local rx, ry = find(x), find(y)
    if rx ~= ry then parent[rx] = ry end
  end
  for k = 1, K do
    for _, s in ipairs(segs[k]) do union(s.u, s.v) end
  end
  for k = 1, K - 1 do
    for j = 1, J do if cp[gid(k, j)] then union(gid(k, j), gid(k + 1, j)) end end
  end
  for _, cap in ipairs(caps) do union(cap.u, cap.v) end
  local pitches, counts = {}, {}
  for k = 1, K do
    for j = 1, J - 1 do
      local bl = plan.blocks[j]
      for i = 1, bl.n do
        local a = bl.a0 + (i - 0.5) * PW
        local seg
        for _, sg in ipairs(segs[k]) do
          if a >= sg.a0 and a <= sg.a1 then seg = sg break end
        end
        for _, ca in ipairs(cols[k]) do
          if abs(a - ca) < PW / 2 + LW / 2 - 1e-6 then seg = nil end
        end
        -- (on the run: the whole pitch's width beside the lane)
        local onRun = false
        for _, run in ipairs(runsOf[k]) do
          if a - PW / 2 >= run[1] - 1e-6 and a + PW / 2 <= run[2] + 1e-6 then onRun = true end
        end
        if seg and onRun then
          for _, sd in ipairs({ -1, 1 }) do
            -- (a pitch as deep as there is room for: on a lot, a row of its stalls)
            local d = plan.depth and plan.depth[k][sd] or PD
            local b = bs[k] + sd * (LW / 2 + d / 2)
            local r = R(a, b, PW / 2, d / 2)
            if d >= M.STALL_D and gridOk(W, r, area, F, true) then
              -- (beside a lane to a blind end: only if a way in or out opens that end, so not counted)
              local c = find(seg.u)
              pitches[#pitches + 1] = { k = k, j = j, s = sd, a = a, b = b, d = d, rect = r, comp = c, seg = seg.key,
                blind = seg.blind }
              if not seg.blind then counts[c] = (counts[c] or 0) + 1 end
            end
          end
        end
      end
    end
  end
  local best, bc = nil, 0
  for c, n in pairs(counts) do
    if n > bc or (n == bc and best and tostring(c) < tostring(best)) then best, bc = c, n end
  end
  plan.node, plan.cp, plan.segs, plan.find, plan.pitches, plan.comp, plan.count = node, cp, segs, find, pitches, best,
    bc
  plan.caps = caps
  return plan
end

-- A whole lot's own aisles, its lanes where it has them: the way they run (the mapped aisles' most length, else
-- across its stall rows), and where. Their lines across the frame (bs): the mapped aisles', else between two stall
-- rows with room to drive between them (and beyond the outer rows, where the lot goes on that far); the cross aisles'
-- along it (musts). nil when it has none.
M.AISLE_MIN_M = 4           -- two stall rows' edges this far apart or more: an aisle between them
M.EDGE_AISLE_M = 4          -- a lot's aisle this near its outline is its own
local function lotAisles(W, lot)
  local poly = lot.poly
  local segs = {}
  for _, p in ipairs(gridNear(W.accessGrid, lot.R, 2)) do
    local rd = p.way
    -- (an aisle round the lot's edge may run along its outline: within a few metres of it)
    -- (and a service road through it, as its aisles often are; not a driveway in)
    local own = rd and (M.LOT_ROADS[rd.subclass or ''] or (M.LOT_THROUGH[rd.class or ''] and rd.subclass ~= 'driveway'))
    if own and polyDist(poly, (p[1] + p[3]) / 2, (p[2] + p[4]) / 2) <= M.EDGE_AISLE_M then
      segs[#segs + 1] = { p[1], p[2], p[3], p[4] }
    end
  end
  -- (the way most of them run: by 5 degree bins, then the mean of those near it)
  local function mainWay(items)
    local bins = {}
    for _, it in ipairs(items) do
      local q = floor(math.deg(math.atan2(it[2], it[1]) % math.pi) / 5) % 36
      bins[q] = (bins[q] or 0) + it[3]
    end
    local bq, bw
    for q, wt in pairs(bins) do if not bw or wt > bw or (wt == bw and q < bq) then bq, bw = q, wt end end
    if not bq then return nil end
    local mid = math.rad(bq * 5 + 2.5)
    local sx, sy = 0, 0
    for _, it in ipairs(items) do
      local ang = math.atan2(it[2], it[1]) % math.pi
      if abs(((ang - mid + math.pi / 2) % math.pi) - math.pi / 2) <= math.rad(7.5) then
        sx, sy = sx + math.cos(2 * ang) * it[3], sy + math.sin(2 * ang) * it[3]
      end
    end
    local a = math.atan2(sy, sx) / 2
    return math.cos(a), math.sin(a)
  end
  local items, total = {}, 0
  for _, sg in ipairs(segs) do
    local l = len(sg[3] - sg[1], sg[4] - sg[2])
    items[#items + 1] = { sg[3] - sg[1], sg[4] - sg[2], l }
    total = total + l
  end
  local mapped = total >= 20
  if not mapped then
    items = {}
    for _, st in ipairs(lot.stalls or {}) do
      local h = math.rad(st.heading or 0)
      items[#items + 1] = { -math.sin(h), math.cos(h), 1 }      -- (a row runs across its cars' heading)
    end
  end
  local ux, uy = mainWay(items)
  if not ux then return nil end
  -- the frame: round the lot's outline, along that way
  local a0, a1, b0, b1 = math.huge, -math.huge, math.huge, -math.huge
  for _, q in ipairs(poly) do
    local a, b = q[1] * ux + q[2] * uy, -q[1] * uy + q[2] * ux
    a0, a1, b0, b1 = min(a0, a), max(a1, a), min(b0, b), max(b1, b)
  end
  local am, bm = (a0 + a1) / 2, (b0 + b1) / 2
  local F = rect(ux * am - uy * bm, uy * am + ux * bm, ux, uy, (a1 - a0) / 2, (b1 - b0) / 2)
  -- (offsets within `near` of the next as one line, at their weighed mean; lines weighing minW or more)
  local function lines(list, near, minW)
    table.sort(list, function(p, q) return p[1] < q[1] end)
    local groups, cur = {}, nil
    for _, it in ipairs(list) do
      if cur and it[1] - cur.last <= near then
        cur.s, cur.w, cur.last = cur.s + it[1] * it[2], cur.w + it[2], it[1]
      else
        cur = { s = it[1] * it[2], w = it[2], last = it[1] }
        groups[#groups + 1] = cur
      end
    end
    local out = {}
    for _, g in ipairs(groups) do if g.w >= minW then out[#out + 1] = g.s / g.w end end
    return out
  end
  local bs, musts = {}, {}
  if mapped then
    local along, across = {}, {}
    for _, sg in ipairs(segs) do
      local dx, dy = sg[3] - sg[1], sg[4] - sg[2]
      local l = len(dx, dy)
      local c = abs(dx * ux + dy * uy) / max(l, 1e-6)
      local ma, mb = local_(F, (sg[1] + sg[3]) / 2, (sg[2] + sg[4]) / 2)
      if c >= 0.97 then along[#along + 1] = { mb, l } elseif c <= 0.25 then across[#across + 1] = { ma, l } end
    end
    bs = lines(along, 3, 15)
    musts = lines(across, 3, 8)
  else
    local rows = {}
    for _, st in ipairs(lot.stalls or {}) do
      local _, b = local_(F, st.x, st.y)
      rows[#rows + 1] = { b, 1 }
    end
    local rl = lines(rows, 1.5, 3)
    for q = 2, #rl do
      if rl[q] - rl[q - 1] - M.STALL_D >= max(M.AISLE_MIN_M, M.GRID_LANE_W - 0.5) then bs[#bs + 1] = (rl[q] + rl[q - 1]) / 2 end
    end
    if #rl > 0 then
      local LW = M.GRID_LANE_W
      if rl[1] - M.STALL_D / 2 + F.hw >= max(M.AISLE_MIN_M, M.GRID_LANE_W) then table.insert(bs, 1, rl[1] - M.STALL_D / 2 - LW / 2) end
      if F.hw - rl[#rl] - M.STALL_D / 2 >= max(M.AISLE_MIN_M, M.GRID_LANE_W) then bs[#bs + 1] = rl[#rl] + M.STALL_D / 2 + LW / 2 end
    end
  end
  if #bs == 0 then return nil end
  return F, bs, musts
end
M._lotAisles = function(world, lot) return lotAisles(prepare(world), lot) end

-- the grid on a lot's own aisles: each a lane, its pitches as deep as the room to the next (a row of stalls)
local function aislePlan(W, lot, ents)
  local F, bs, musts = lotAisles(W, lot)
  if not F then return nil end
  local LW = M.GRID_LANE_W
  for q, e in ipairs(ents or {}) do
    local ea, eb = local_(F, e.x, e.y)
    if q <= M.ENTRANCE_TRIES and abs(eb) > F.hw - M.PITCH_D then musts[#musts + 1] = ea end
  end
  local as_, blocks = crossLines(F, musts)
  local depth = {}
  for k = 1, #bs do
    local lo = k > 1 and (bs[k] - bs[k - 1] - LW) / 2 or bs[k] - LW / 2 + F.hw
    local hi = k < #bs and (bs[k + 1] - bs[k] - LW) / 2 or F.hw - bs[k] - LW / 2
    depth[k] = { [-1] = min(M.PITCH_D, lo), [1] = min(M.PITCH_D, hi) }
  end
  return gridBuild(W, { F = F, bs = bs, as = as_, blocks = blocks, mode = 'aisle', depth = depth }, lot.poly)
end

M._aislePlan = function(world, lot, ents) return aislePlan(prepare(world), lot, ents) end

-- The grid for a park: in a fixed frame its one way; on a whole lot the lines turned either way and slid across it,
-- the one with the most pitches joined up kept
gridPlan = function(W, F, area, mode, ents, lot)
  if mode == 'fixed' then return gridBuild(W, gridLines(F, 'fixed', 0, 0), area) end
  -- (each kept by its pitches less those the ways in from the first two entrances would run over, straight in to
  -- the nearest lane)
  local function net(plan)
    local lost = {}
    for q = 1, min(2, #(ents or {})) do
      local ea, eb = local_(plan.F, ents[q].x, ents[q].y)
      local lb
      for _, b in ipairs(plan.bs) do if not lb or abs(b - eb) < abs(lb - eb) then lb = b end end
      for _, p in ipairs(plan.pitches) do
        if lb and p.comp == plan.comp and not p.blind and abs(p.a - ea) < M.PITCH_W / 2 + M.ACCESS_HALF + 1.2
          and (p.b - eb) * (p.b - lb) < 0 then
          lost[p] = true
        end
      end
    end
    local n = plan.count
    for _ in pairs(lost) do n = n - 1 end
    plan.net = n
    return n
  end
  -- (a lot's own aisles, where it has them: its lanes when they hold the field, or as many as any other way round)
  local aisle = lot and aislePlan(W, lot, ents)
  if aisle and aisle.count >= max(M.MIN_CREWS, W.cars or M.FIELD_DEFAULT) then return aisle end
  local best
  local MOD = gridModule()
  local BL = gridBlockL(M.GRID_BLOCK)
  for _, G in ipairs({ F, rect(F.cx, F.cy, -F.uy, F.ux, F.hw, F.hl) }) do
    -- (fitted to the lot's rectangle, from either long side; then slid over it)
    for _, H in ipairs({ G, rect(G.cx, G.cy, -G.ux, -G.uy, G.hl, G.hw) }) do
      -- (a cross street through each way in on a long side, so it leads straight in between the pitches)
      local musts = {}
      for q, e in ipairs(ents or {}) do
        local ea, eb = local_(H, e.x, e.y)
        if q <= M.ENTRANCE_TRIES and abs(eb) > H.hw - M.PITCH_D then musts[#musts + 1] = ea end
      end
      local plan = gridBuild(W, gridLines(H, 'fixed', 0, 0, musts), area)
      if net(plan) > (best and best.net or -1) then best = plan end
    end
    for _, per in ipairs(M.GRID_BLOCKS_LOT) do
      local BLp = gridBlockL(per)
      for pb = 0, 3 do
        for pa = 0, 2 do
          local plan = gridBuild(W, gridLines(G, 'lot', pa * BLp / 3, pb * MOD / 4, nil, per), area)
          if net(plan) > (best and best.net or -1) then best = plan end
        end
      end
    end
  end
  if aisle and aisle.count >= M.MIN_CREWS and aisle.count >= (best and best.count or 0) then return aisle end
  return best
end
M._gridPlan = function(world, F, area, mode, ents) return gridPlan(prepare(world), F, area, mode, ents) end

-- the park's own ways: on a lot its paving; elsewhere gravel, or asphalt in a town
local function surfaceOf(W, c)
  if c.whole or c.kind == 'lot' then return 'lot' end
  local n, T = 0, M.TOWN_M
  for _, poly in ipairs(gridNear(W.bGrid, rect(c.rect.cx, c.rect.cy, 1, 0, T, T), 0)) do
    local p = poly[1]
    if p and len(p[1] - c.rect.cx, p[2] - c.rect.cy) <= T then n = n + 1 end
  end
  return n >= M.TOWN_BUILDINGS and 'asphalt' or 'gravel'
end
M._surfaceOf = function(world, c) return surfaceOf(prepare(world), c) end

-- shortest ways over a small graph (nodes P, edges E { u, v, key }): dist and prev from s, ignoring node `skip`
local function graphDist(P, E, s, skip)
  local adj = {}
  for _, e in ipairs(E) do
    if e.u ~= skip and e.v ~= skip then
      local l = len(P[e.u][1] - P[e.v][1], P[e.u][2] - P[e.v][2])
      adj[e.u] = adj[e.u] or {}
      adj[e.v] = adj[e.v] or {}
      table.insert(adj[e.u], { e.v, l, e })
      table.insert(adj[e.v], { e.u, l, e })
    end
  end
  local dist, prev, done = { [s] = 0 }, {}, {}
  while true do
    local u, du
    for n, d in pairs(dist) do
      if not done[n] and (not du or d < du) then u, du = n, d end
    end
    if not u then break end
    done[u] = true
    for _, q in ipairs(adj[u] or {}) do
      local nd = du + q[2]
      if not dist[q[1]] or nd < dist[q[1]] - 1e-9 then dist[q[1]], prev[q[1]] = nd, { u, q[3] } end
    end
  end
  return dist, prev
end
local function graphPath(prev, s, t)
  local nodes, edges = { t }, {}
  local n = t
  while n ~= s do
    local p = prev[n]
    if not p then return nil end
    table.insert(nodes, 1, p[1])
    edges[#edges + 1] = p[2]
    n = p[1]
  end
  return nodes, edges
end

-- A service park on its grid: the crews' pitches filled nearest the way in, up to the field (cars), yours the one
-- on the shortest way from in to out; your stop in the lane in front of your tent, the way on past it and round to
-- the way out by the lanes. Its lanes and cross streets kept where they serve a tent or the way through.
local function gridLayout(W, c, cars)
  tick()
  local plan = c.grid
  local F, bs, as_ = plan.F, plan.bs, plan.as
  local LW, PW, PD = M.GRID_LANE_W, M.PITCH_W, M.PITCH_D
  local items, stops, blocks, ways, pitchesOut = {}, {}, {}, {}, {}
  local function put(kind, x, y, dx, dy, extra)
    local it = { kind = kind, x = x, y = y, dx = dx, dy = dy }
    for k, v in pairs(extra or {}) do it[k] = v end
    items[#items + 1] = it
    return it
  end
  local fail = { items = items, stops = stops, slots = 0, blocks = blocks, grid = true }
  if not plan.comp then return fail end
  -- the graph: nodes P (x, y and a, b in the frame), edges E (each its piece's key)
  local P, E = {}, {}
  local segOf = {}
  for k = 1, #bs do
    for _, sg in ipairs(plan.segs[k]) do
      if plan.find(sg.u) == plan.comp then
        for _, q in ipairs({ { sg.u, sg.a0 }, { sg.v, sg.a1 } }) do
          local x, y = at(F, q[2], bs[k])
          P[q[1]] = { x, y, a = q[2], b = bs[k], k = k }
        end
        E[#E + 1] = { u = sg.u, v = sg.v, key = sg.key }
        segOf[sg.key] = sg
      end
    end
  end
  for k = 1, #bs - 1 do
    for j = 1, #as_ do
      local n = gid(k, j)
      if P[n] and plan.cp[n] and P[gid(k + 1, j)] then E[#E + 1] = { u = n, v = gid(k + 1, j), key = 'C' .. n } end
    end
  end
  for i, cap in ipairs(plan.caps or {}) do
    if P[cap.u] and P[cap.v] then E[#E + 1] = { u = cap.u, v = cap.v, key = 'K' .. i } end
  end
  local function split(e, name, x, y)
    local a, b = local_(F, x, y)
    P[name] = { x, y, a = a, b = b }
    for i, q in ipairs(E) do
      if q == e then table.remove(E, i) break end
    end
    E[#E + 1] = { u = e.u, v = name, key = e.key }
    E[#E + 1] = { u = name, v = e.v, key = e.key }
  end
  local pitches = {}
  local blindP, opened = {}, {}
  for _, p in ipairs(plan.pitches) do
    if p.comp == plan.comp then
      if p.blind then blindP[#blindP + 1] = p else pitches[#pitches + 1] = p end
    end
  end
  -- the ways in: from the lot's entrance (a whole lot) or the frame's road side at its first / last cross street
  local ents = {}
  if c.whole then
    local function copy(e)
      if not e then return nil end
      local o = {}
      for k, v in pairs(e) do o[k] = v end
      return o
    end
    ents[1] = copy(c.entIn)
    ents[2] = not c.combined and copy(c.entOut) or nil
  else
    -- (each at the cross street nearest its end that meets the first lane: straight in from the road side)
    local function endAt(j0, j1, step, skip)
      for j = j0, j1, step do
        if j ~= skip and P[gid(1, j)] then
          local x, y = at(F, as_[j], -F.hw)
          local d, rx, ry = nearestRoad(W, x, y, M.LOT_ACCESS_M + 20, false)
          if rx and d <= M.LOT_ACCESS_M then return { x = x, y = y, rx = rx, ry = ry }, j end
        end
      end
    end
    local e1, j1 = endAt(1, #as_, 1)
    if not e1 then return fail end
    ents[1], ents[2] = e1, endAt(#as_, j1 + 1, -1)       -- (one way in and out where only one cross street serves)
    if c.flip and ents[2] then ents[1], ents[2] = ents[2], ents[1] end
  end
  local function blocked(ar)
    for _, poly in ipairs(gridNear(W.bGrid, ar, 0)) do if polyHits(ar, poly, 0.3) then return true end end
    for _, t in ipairs(gridNear(W.tGrid, ar, 2)) do if inside(ar, t[1], t[2], 0.3) then return true end end
    for _, e in ipairs(gridNear(W.wGrid, ar, 0)) do if segHits(ar, e[1], e[2], e[3], e[4], 0) then return true end end
    return false
  end
  local gone = {}
  local function attach(e, name)
    local best
    -- (a leg of the way in: nil where something stands on it, else what it costs; square to the grid or not)
    local function leg(ax, ay, bx, by)
      local L = len(bx - ax, by - ay)
      if L <= 0.5 then return 0, true end
      local dx, dy = (bx - ax) / L, (by - ay) / L
      if blocked(rect((ax + bx) / 2, (ay + by) / 2, dx, dy, L / 2, M.ACCESS_HALF)) then return nil end
      local cost = L
      for _, p in ipairs(pitches) do
        if segHits(p.rect, ax, ay, bx, by, -M.ACCESS_HALF + 0.2) then cost = cost + M.ACCESS_PITCH_COST end
      end
      local cu = abs(dx * F.ux + dy * F.uy)
      return cost, max(cu, sqrt(max(0, 1 - cu * cu))) >= 0.97
    end
    -- (straight to it, or square to the grid with one turn: along the lanes then across, or across then along)
    local function try(fx, fy, edge, node)
      local c, sq = leg(e.x, e.y, fx, fy)
      if c then
        if not sq then c = c + M.ACCESS_ALIGN_COST end
        if not best or c < best.cost then best = { cost = c, x = fx, y = fy, edge = edge, node = node, pts = { { fx, fy } } } end
      end
      local ra, rb = (fx - e.x) * F.ux + (fy - e.y) * F.uy, (fx - e.x) * -F.uy + (fy - e.y) * F.ux
      if abs(ra) > 0.5 and abs(rb) > 0.5 then
        for _, cn in ipairs({ { e.x + F.ux * ra, e.y + F.uy * ra }, { e.x - F.uy * rb, e.y + F.ux * rb } }) do
          local c1 = leg(e.x, e.y, cn[1], cn[2])
          local c2 = c1 and leg(cn[1], cn[2], fx, fy)
          if c2 and (not best or c1 + c2 < best.cost) then
            best = { cost = c1 + c2, x = fx, y = fy, edge = edge, node = node, pts = { cn, { fx, fy } } }
          end
        end
      end
    end
    for n, p in pairs(P) do try(p[1], p[2], nil, n) end
    for _, q in ipairs(E) do
      local d, px, py = segDist(e.x, e.y, P[q.u][1], P[q.u][2], P[q.v][1], P[q.v][2])
      if len(px - P[q.u][1], py - P[q.u][2]) > 1 and len(px - P[q.v][1], py - P[q.v][2]) > 1 then try(px, py, q) end
    end
    if not best then return nil end
    -- (a way in that runs onto a lane or a cross street on its way to the one it was laid to joins the first it
    -- meets: else the way through runs on and back)
    local path, hit = { { e.x, e.y } }, nil
    for _, q in ipairs(best.pts) do path[#path + 1] = q end
    for i = 2, #path do
      local ax, ay, bx, by = path[i - 1][1], path[i - 1][2], path[i][1], path[i][2]
      local L = len(bx - ax, by - ay)
      for t = 0.5, L - 0.5, 0.5 do
        local px, py = ax + (bx - ax) * t / L, ay + (by - ay) * t / L
        for _, q in ipairs(E) do
          local d, fx, fy = segDist(px, py, P[q.u][1], P[q.u][2], P[q.v][1], P[q.v][2])
          if d <= LW / 2 - 0.5 then hit = { q = q, x = fx, y = fy, i = i } break end
        end
        if hit then break end
      end
      if hit then break end
    end
    if hit then
      local q = hit.q
      local nb = { x = hit.x, y = hit.y, edge = q }
      for _, n in ipairs({ q.u, q.v }) do
        if len(P[n][1] - hit.x, P[n][2] - hit.y) <= LW / 2 then nb = { x = P[n][1], y = P[n][2], node = n } end
      end
      -- (the leg it was on runs on to where it meets: its last corner, then straight there)
      local pts = {}
      for i = 2, hit.i - 1 do pts[#pts + 1] = path[i] end
      pts[#pts + 1] = { nb.x, nb.y }
      nb.pts = pts
      best = nb
    end
    -- (where it ends up nearer the road than the way in's own point: straight from the road)
    if e.rx and len(best.x - e.rx, best.y - e.ry) + 2 < len(e.x - e.rx, e.y - e.ry)
      and leg(e.rx, e.ry, best.x, best.y) then
      e.x, e.y = e.rx, e.ry
      best.pts = { { best.x, best.y } }
    end
    -- (where it ends up just by the way in: straight there)
    if len(best.x - e.x, best.y - e.y) <= LW and leg(e.x, e.y, best.x, best.y) then best.pts = { { best.x, best.y } } end
    local node = best.node
    -- (a lane's blind end the way in meets: that lane leads somewhere after all)
    if type(node) == 'string' and node:sub(1, 1) == 'e' then
      for _, q in ipairs(E) do if q.u == node or q.v == node then opened[q.key] = true end end
    end
    if best.edge then split(best.edge, name, best.x, best.y) node = name end
    ways[#ways + 1] = { e.rx, e.ry, e.x, e.y, half = M.ACCESS_HALF, kind = 'access' }
    local px, py = e.x, e.y
    for _, q in ipairs(best.pts) do
      for _, p in ipairs(pitches) do
        if segHits(p.rect, px, py, q[1], q[2], -M.ACCESS_HALF + 0.2) then gone[p] = true end
      end
      ways[#ways + 1] = { px, py, q[1], q[2], half = M.ACCESS_HALF, kind = 'access' }
      px, py = q[1], q[2]
    end
    e.toward = best.pts[1]
    e.legs = best.pts
    return node
  end
  local nIn = attach(ents[1], 'in')
  if not nIn then return fail end
  local nOut = nIn
  if ents[2] then
    nOut = attach(ents[2], 'out')
    if not nOut then return fail end
  end
  -- (a lane to a blind end that a way in or out opens is a lane through: its pitches too, clear of the ways in)
  for _, p in ipairs(blindP) do
    if opened[p.seg] then
      local clear = true
      for _, wy in ipairs(ways) do
        if wy.kind == 'access' and segHits(p.rect, wy[1], wy[2], wy[3], wy[4], -M.ACCESS_HALF + 0.2) then clear = false end
      end
      if clear then pitches[#pitches + 1] = p end
    end
  end
  -- the boards: either side of each way in, a few metres in from the lot's edge
  local function boards(kind, e, n)
    local tw = e.toward or P[n]
    local dx, dy = tw[1] - e.x, tw[2] - e.y
    local L = len(dx, dy)
    if L < 1e-6 then dx, dy, L = F.cx - e.x, F.cy - e.y, 1 end
    dx, dy = dx / max(1e-6, len(dx, dy)), dy / max(1e-6, len(dx, dy))
    local t = L >= 10 and 4 or L / 2
    local bx, by = e.x + dx * t, e.y + dy * t
    local o = M.ACCESS_HALF + 0.7
    put(kind, bx - dy * o, by + dx * o, dx, dy)
    put(kind, bx + dy * o, by - dx * o, dx, dy)
    for _, p in ipairs(pitches) do
      if inside(p.rect, bx - dy * o, by + dx * o, -0.5) or inside(p.rect, bx + dy * o, by - dx * o, -0.5) then
        gone[p] = true
      end
    end
    return { bx, by }
  end
  if ents[2] then
    stops.inAt = boards('tcIn', ents[1], nIn)
    stops.outAt = boards('tcOut', ents[2], nOut)
  else
    stops.inAt = boards('tcInOut', ents[1], nIn)
    stops.outAt = stops.inAt
  end
  -- the pitches filled nearest the way in, along the lanes
  local dIn, prevIn = graphDist(P, E, nIn)
  local dOut = graphDist(P, E, nOut)
  local function onLane(p, dist)
    local best = math.huge
    for _, e in ipairs(E) do
      if e.key == p.seg then
        for _, n in ipairs({ e.u, e.v }) do
          if dist[n] then best = min(best, dist[n] + abs(P[n].a - p.a)) end
        end
      end
    end
    return best
  end
  local free = {}
  for _, p in ipairs(pitches) do
    if not gone[p] then
      p.dIn, p.dOut = onLane(p, dIn), onLane(p, dOut)
      if p.dIn < math.huge and p.dOut < math.huge then free[#free + 1] = p end
    end
  end
  -- (filled a lane's stretch at a time, nearest the way in first: no tent left on its own far from the rest)
  local segD = {}
  for _, p in ipairs(free) do segD[p.seg] = min(segD[p.seg] or math.huge, p.dIn) end
  -- (a pitch with none beside or behind it last: a tent on its own only when the field needs it)
  for _, p in ipairs(free) do
    p.lone = true
    for _, q in ipairs(free) do
      if q ~= p and len(q.rect.cx - p.rect.cx, q.rect.cy - p.rect.cy) <= max(M.PITCH_W, M.PITCH_D) + 0.5 then
        p.lone = false break
      end
    end
  end
  table.sort(free, function(a, b)
    if a.lone ~= b.lone then return not a.lone end
    if a.seg ~= b.seg then
      if abs(segD[a.seg] - segD[b.seg]) > 1e-6 then return segD[a.seg] < segD[b.seg] end
      return a.seg < b.seg
    end
    if abs(a.dIn - b.dIn) > 1e-6 then return a.dIn < b.dIn end
    if a.k ~= b.k then return a.k < b.k end
    return a.a < b.a or (a.a == b.a and a.s < b.s)
  end)
  local filled = {}
  for i = 1, min(#free, cars) do filled[i] = free[i] end
  if #filled == 0 then return fail end
  -- (yours: the one nearest the ways in and out; not the first past a corner, where the bay would be a hairpin)
  local function ownCost(p)
    local room, bestD = math.huge, math.huge
    for _, e in ipairs(E) do
      if e.key == p.seg then
        for _, n in ipairs({ e.u, e.v }) do
          if dIn[n] and P[n].a and dIn[n] + abs(P[n].a - p.a) < bestD then
            bestD, room = dIn[n] + abs(P[n].a - p.a), abs(P[n].a - p.a)
          end
        end
      end
    end
    return p.dIn + p.dOut + (room < LW / 2 + M.BAY_D + 2 and M.OWN_CORNER_COST or 0)
  end
  local own, ownC
  for _, p in ipairs(filled) do
    local cst = ownCost(p)
    if not own or cst < ownC - 1e-6 then own, ownC = p, cst end
  end
  -- your stop: in the lane in front of your tent
  local sx, sy = at(F, own.a, bs[own.k])
  local se
  for _, e in ipairs(E) do
    if e.key == own.seg then
      local a0, a1 = min(P[e.u].a, P[e.v].a), max(P[e.u].a, P[e.v].a)
      if own.a > a0 + 0.5 and own.a < a1 - 0.5 then se = e break end
    end
  end
  if not se then return fail end
  split(se, 'stop', sx, sy)
  -- the way through: in, along the lanes to your stop, on past it and round to the way out
  dIn, prevIn = graphDist(P, E, nIn)
  local p1, e1 = graphPath(prevIn, nIn, 'stop')
  if not p1 then return fail end
  local from = P[p1[#p1 - 1] or nIn]
  local fx, fy = sx - from[1], sy - from[2]
  local ahead
  for _, e in ipairs(E) do
    local o = e.u == 'stop' and e.v or e.v == 'stop' and e.u or nil
    if o and (P[o][1] - sx) * fx + (P[o][2] - sy) * fy > 0 then ahead = o end
  end
  local p2, e2
  if ahead then
    local dA, prevA = graphDist(P, E, ahead, 'stop')
    local dS = graphDist(P, E, 'stop')
    if dA[nOut] and dA[nOut] + len(P[ahead][1] - sx, P[ahead][2] - sy) <= (dS[nOut] or math.huge) + M.LOOP_MAX_M then
      local q, qe = graphPath(prevA, ahead, nOut)
      if q then
        p2 = { 'stop' }
        for _, n in ipairs(q) do p2[#p2 + 1] = n end
        e2 = qe
        for _, e in ipairs(E) do
          if (e.u == 'stop' and e.v == ahead) or (e.v == 'stop' and e.u == ahead) then e2[#e2 + 1] = e end
        end
      end
    end
  end
  if not p2 then
    local _, prevS = graphDist(P, E, 'stop')
    p2, e2 = graphPath(prevS, 'stop', nOut)
    if not p2 then return fail end
  end
  -- the lanes kept: those with a tent, the way through, the ways from the way in to each tent's lane, and the cross
  -- streets between two kept lanes
  local keep = {}
  for _, e in ipairs(e1) do keep[e.key] = true end
  for _, e in ipairs(e2) do keep[e.key] = true end
  local dAll, prevAll = graphDist(P, E, nIn)
  for _, p in ipairs(filled) do
    keep[p.seg] = true
    local tgt, td
    for _, e in ipairs(E) do
      if e.key == p.seg then
        for _, n in ipairs({ e.u, e.v }) do
          if dAll[n] and (not td or dAll[n] < td) then tgt, td = n, dAll[n] end
        end
      end
    end
    if tgt then
      local _, es = graphPath(prevAll, nIn, tgt)
      for _, e in ipairs(es or {}) do keep[e.key] = true end
    end
  end
  local touched = {}
  for key, sg in pairs(segOf) do
    if keep[key] then touched[sg.u], touched[sg.v] = true, true end
  end
  for k = 1, #bs - 1 do
    for j = 1, #as_ do
      local n = gid(k, j)
      if plan.cp[n] and touched[n] and touched[gid(k + 1, j)] and P[n] and P[gid(k + 1, j)] then keep['C' .. n] = true end
    end
  end
  for i, cap in ipairs(plan.caps or {}) do
    if touched[cap.u] and touched[cap.v] then keep['K' .. i] = true end
  end
  -- (no way kept ends blind: a kept piece's end that meets no other is carried on by the shortest way to the rest)
  local open = {}
  for _, e in ipairs(E) do if not (segOf[e.key] and segOf[e.key].blind) then open[#open + 1] = e end end
  local stuck = {}
  for _ = 1, 100 do
    local deg = { [nIn] = 1, [nOut] = 1 }
    for _, e in ipairs(E) do
      if keep[e.key] then deg[e.u], deg[e.v] = (deg[e.u] or 0) + 1, (deg[e.v] or 0) + 1 end
    end
    local dead
    local names = {}
    for n in pairs(deg) do names[#names + 1] = n end
    table.sort(names, function(a, b) return tostring(a) < tostring(b) end)
    for _, n in ipairs(names) do if deg[n] == 1 and not stuck[n] then dead = n break end end
    if not dead then break end
    -- (over the pieces not yet kept, to the nearest kept one)
    local free_ = {}
    for _, e in ipairs(open) do if not keep[e.key] then free_[#free_ + 1] = e end end
    local dd, pv = graphDist(P, free_, dead)
    local tgt, td
    for n, d in pairs(dd) do
      if n ~= dead and (deg[n] or 0) >= 1 and (not td or d < td - 1e-9 or (abs(d - td) <= 1e-9 and tostring(n) < tostring(tgt))) then
        tgt, td = n, d
      end
    end
    local added = false
    if tgt then
      local _, es = graphPath(pv, dead, tgt)
      for _, e in ipairs(es or {}) do if not keep[e.key] then keep[e.key] = true added = true end end
    end
    if not added then stuck[dead] = true end
  end
  -- (each kept piece from end to end, run on over the junctions; in one order every time)
  local keys = {}
  for key in pairs(segOf) do keys[#keys + 1] = key end
  table.sort(keys)
  for _, key in ipairs(keys) do
    local sg = segOf[key]
    if keep[key] then
      local b = P[sg.u].b
      local ax, ay = at(F, sg.a0 - (sg.uNode and LW / 2 or 0.5), b)
      local bx, by = at(F, sg.a1 + (sg.vNode and LW / 2 or 0.5), b)
      ways[#ways + 1] = { ax, ay, bx, by, half = LW / 2, kind = 'lane' }
    end
  end
  for k = 1, #bs - 1 do
    for j = 1, #as_ do
      local n = gid(k, j)
      if keep['C' .. n] then
        local ax, ay = at(F, as_[j], bs[k] - LW / 2)
        local bx, by = at(F, as_[j], bs[k + 1] + LW / 2)
        ways[#ways + 1] = { ax, ay, bx, by, half = LW / 2, kind = 'cross' }
      end
    end
  end
  for i, cap in ipairs(plan.caps or {}) do
    if keep['K' .. i] then
      local b0, b1 = min(bs[cap.k], bs[cap.m]), max(bs[cap.k], bs[cap.m])
      local ax, ay = at(F, cap.a, b0 - LW / 2)
      local bx, by = at(F, cap.a, b1 + LW / 2)
      ways[#ways + 1] = { ax, ay, bx, by, half = LW / 2, kind = 'cross' }
    end
  end
  -- the tents: at the back of their pitch, open to the lane
  local vx, vy = -F.uy, F.ux
  for _, p in ipairs(filled) do
    local mine = p == own
    local tb = bs[p.k] + p.s * (LW / 2 + p.d - M.GRID_TENT_BACK_M - M.TENT_D / 2)
    local tx, ty = at(F, p.a, tb)
    put('tent', tx, ty, -p.s * vx, -p.s * vy, { own = mine })
    local r = p.rect
    pitchesOut[#pitchesOut + 1] = { cx = r.cx, cy = r.cy, ux = r.ux, uy = r.uy, hl = r.hl, hw = r.hw, own = mine }
    blocks[#blocks + 1] = rect(r.cx, r.cy, r.ux, r.uy, r.hl - 0.3, r.hw - 0.3)
  end
  -- your stop's box, along the lane the way you drive: in front of your tent where the pitch has room for it (you
  -- pull in off the lane and out again), else in the lane (a lot's stall-deep pitch)
  local fl = max(1e-6, len(fx, fy))
  local dxs, dys = fx / fl, fy / fl
  local strip = own.d - M.GRID_TENT_BACK_M - M.TENT_D
  local bx, by, inLane = sx, sy, true
  if strip >= M.BAY_W + 0.3 then
    local bb = bs[own.k] + own.s * (LW / 2 + strip - M.BAY_W / 2 - 0.3)
    bx, by = at(F, own.a, bb)
    inLane = false
  end
  stops.bay = rect(bx, by, dxs, dys, M.BAY_D / 2, M.BAY_W / 2)
  put('bay', bx, by, dxs, dys, { inLane = inLane })
  -- (the warnings: placed on the ways in and out once they are known)
  put('tcWarnIn', ents[1].rx, ents[1].ry, 1, 0)
  if ents[2] then put('tcWarnOut', stops.outAt[1], stops.outAt[2], 1, 0) end
  local function pts(list, first, last)
    local out = { first }
    for _, n in ipairs(list) do out[#out + 1] = { P[n][1], P[n][2] } end
    if last then out[#out + 1] = last end
    return out
  end
  local mid = { pts(p1, stops.inAt), pts(p2, nil, stops.outAt) }
  -- (the ways in and out by their corners)
  local eO = ents[2] or ents[1]
  for i = #(ents[1].legs or {}) - 1, 1, -1 do table.insert(mid[1], 2, ents[1].legs[i]) end
  for i = 1, #(eO.legs or {}) - 1 do table.insert(mid[2], #mid[2], eO.legs[i]) end
  if not inLane then
    -- (off the lane into the bay and back on: from a point on the lane before it, to one after, short of the nodes)
    local m1, m2 = mid[1], mid[2]
    local pb = m1[#m1 - 1]
    local back = min(M.BAY_D, 0.8 * len(sx - pb[1], sy - pb[2]))
    m1[#m1] = { sx - dxs * back, sy - dys * back }
    m1[#m1 + 1] = { bx, by }
    local pn = m2[2]
    local onw = pn and ((pn[1] - sx) * dxs + (pn[2] - sy) * dys) or 0
    m2[1] = { bx, by }
    if onw > 1 then
      local fwd = min(M.BAY_D, 0.8 * onw)
      table.insert(m2, 2, { sx + dxs * fwd, sy + dys * fwd })
    else
      table.insert(m2, 2, { sx, sy })          -- (back out the way you came, where the way on turns round)
    end
  end
  local eIn, eOut = ents[1], ents[2] or ents[1]
  return { items = items, stops = stops, slots = #filled, blocks = blocks, ways = ways, pitches = pitchesOut,
    surface = surfaceOf(W, c), combined = ents[2] == nil, purpose = 'service', grid = true, mid = mid,
    lane = { { eIn.rx, eIn.ry }, stops.inAt, { bx, by }, stops.outAt, { eOut.rx, eOut.ry } },
    ends = { { eIn.rx, eIn.ry }, { eOut.rx, eOut.ry } } }
end
M._gridLayout = function(world, c, cars) return gridLayout(prepare(world), c, cars) end

-- the stalls in rows (the same way, one line, each within ROW_GAP_M of the next), then each row in crews' places
-- of STALLS_PER_CREW: { { x, y, fx, fy (the car's nose), w (along the row) } }
local function slotsOf(stalls, per)
  per = per or M.STALLS_PER_CREW
  -- (by heading, then by line: sorted across the rows, a new row wherever the next stall is a metre or more over)
  local byWay = {}
  for _, s in ipairs(stalls) do
    local deg = floor(((s.heading or 0) % 360) / 5 + 0.5) % 72
    byWay[deg] = byWay[deg] or {}
    table.insert(byWay[deg], s)
  end
  local rows, k = {}, 0
  local ways = {}
  for d in pairs(byWay) do ways[#ways + 1] = d end
  table.sort(ways)
  for _, d in ipairs(ways) do
    local list = byWay[d]
    local h = math.rad(list[1].heading or 0)
    local fx, fy = math.cos(h), math.sin(h)
    table.sort(list, function(a, b) return a.x * fx + a.y * fy < b.x * fx + b.y * fy end)
    local cur
    for i, s in ipairs(list) do
      local p = s.x * fx + s.y * fy
      if not cur or p - cur.last > 1.0 then
        k = k + 1
        cur = { fx = fx, fy = fy, list = {} }
        rows[k] = cur
      end
      cur.last = p
      table.insert(cur.list, s)
    end
  end
  local slots = {}
  local keys = {}
  for k in pairs(rows) do keys[#keys + 1] = k end
  table.sort(keys)                                   -- (the same answer every time)
  for _, k in ipairs(keys) do
    local row = rows[k]
    local sx, sy = -row.fy, row.fx                   -- along the row
    table.sort(row.list, function(a, b) return a.x * sx + a.y * sy < b.x * sx + b.y * sy end)
    local runs, cur = {}, {}
    for i, s in ipairs(row.list) do
      local prev = row.list[i - 1]
      if prev and (s.x - prev.x) * sx + (s.y - prev.y) * sy > M.ROW_GAP_M then runs[#runs + 1] = cur cur = {} end
      cur[#cur + 1] = s
    end
    runs[#runs + 1] = cur
    for _, run in ipairs(runs) do
      local n = floor(#run / per)
      local skip = floor((#run - n * per) / 2)
      for c = 0, n - 1 do
        local x, y = 0, 0
        for j = 1, per do
          local s = run[skip + c * per + j]
          x, y = x + s.x, y + s.y
        end
        slots[#slots + 1] = { x = x / per, y = y / per, fx = row.fx, fy = row.fy,
          w = per * M.STALL_W }
      end
    end
  end
  return slots
end
M._slotsOf = slotsOf

-- a crew's place as a rectangle (long side along the row)
local function slotRect(s) return rect(s.x, s.y, -s.fy, s.fx, s.w / 2, M.STALL_D / 2) end

-- the lot's entrances: where a way crosses its outline (its own driveways where the map has them), else where a road
-- runs within ENTRANCE_M of it; each { x, y, road = the road it leads to, rx, ry (the point on it), rank }
M.LEADS_OUT_M = 3
M.ENTRANCE_TRIES = 4        -- a whole lot's first this many entrances tried for its ways in and out
local function entrancesOf(W, lot)
  local poly = lot.poly
  local n = #poly
  local pts = {}
  local box = rect(lot.R.cx, lot.R.cy, lot.R.ux, lot.R.uy, lot.R.hl + 5, lot.R.hw + 5)
  -- (a way that ends at the outline, as an aisle often does, leads nowhere: only one that goes on out of the lot)
  local leads = {}
  local function leadsOut(way)
    if leads[way] == nil then
      leads[way] = false
      for _, q in ipairs(way.pts) do
        if not inPoly(poly, q[1], q[2]) and polyDist(poly, q[1], q[2]) > M.LEADS_OUT_M then leads[way] = true break end
      end
    end
    return leads[way]
  end
  for _, p in ipairs(gridNear(W.accessGrid, box, 0)) do
    for i = 1, (not p.way or leadsOut(p.way)) and n or 0 do
      local a, b = poly[i], poly[i % n + 1]
      local x, y = segCross(p[1], p[2], p[3], p[4], a[1], a[2], b[1], b[2])
      if x then pts[#pts + 1] = { x, y } end
    end
  end
  local out = {}
  if #pts > 0 then
    -- one entrance per bunch (a driveway's two edges)
    for _, p in ipairs(pts) do
      local hit
      for _, e in ipairs(out) do
        if len(p[1] - e.sx / e.n, p[2] - e.sy / e.n) <= M.ENTRANCE_MERGE_M then hit = e break end
      end
      if hit then hit.sx, hit.sy, hit.n = hit.sx + p[1], hit.sy + p[2], hit.n + 1
      else out[#out + 1] = { sx = p[1], sy = p[2], n = 1 } end
    end
  else
    -- (no driveway on the map, as in the game: the outline every ENTRANCE_STEP_M, each stretch of it a road runs
    -- within ENTRANCE_M of is one way in, at its middle: a lot along one road has one entrance)
    local ring = {}
    for i = 1, n do
      local a, b = poly[i], poly[i % n + 1]
      local k = max(1, floor(len(b[1] - a[1], b[2] - a[2]) / M.ENTRANCE_STEP_M))
      for j = 0, k - 1 do
        local x, y = a[1] + (b[1] - a[1]) * j / k, a[2] + (b[2] - a[2]) * j / k
        local d, _, _, rd = nearestRoad(W, x, y, M.ENTRANCE_M + 8, false)
        ring[#ring + 1] = { x, y, near = rd ~= nil and d <= M.ENTRANCE_M + (rd.half or 3) }
      end
    end
    local m = #ring
    local start
    for i = 1, m do
      if not ring[i].near then start = i break end
    end
    if not start then
      if m > 0 then out[1] = { sx = ring[1][1], sy = ring[1][2], n = 1 } end
    else
      local run = {}
      for k = 1, m do
        local q = ring[(start + k - 1) % m + 1]
        if q.near then run[#run + 1] = q end
        if (not q.near or k == m) and #run > 0 then
          local mid = run[floor((#run + 1) / 2)]
          out[#out + 1] = { sx = mid[1], sy = mid[2], n = 1 }
          run = {}
        end
      end
    end
  end
  local ents = {}
  for _, e in ipairs(out) do
    local x, y = e.sx / e.n, e.sy / e.n
    local d, rx, ry, rd = nearestRoad(W, x, y, M.LOT_ACCESS_M + 20, false)
    if rd and d <= M.LOT_ACCESS_M then
      ents[#ents + 1] = { x = x, y = y, road = rd, rx = rx, ry = ry, rank = M.ROAD_RANK[rd.class or ''] or 1 }
    end
  end
  table.sort(ents, function(a, b)
    if a.rank ~= b.rank then return a.rank > b.rank end
    return len(a.x, a.y) < len(b.x, b.y)
  end)
  return ents
end
M._entrancesOf = function(world, lot) return entrancesOf(prepare(world), lot) end

-- the organiser's own points round the stop (the stop's point, its other controls, the check-in, the refuel...): a lot
-- they stand in is the one they use. world.hints { { x, y, w } }: w their weight, less for a place only found from its
-- street address (GEOCODED_W) than one from the route book's GPS; the stop's own point is world.pointW (default 1) times POINT_W.
-- (one count for points at the same spot: an event lists one gate as three controls)
local function hintsOf(W)
  if W.hints then return W.hints end
  -- (the caller says how good the stop's point is: left out, it counts as GPS and the lot it is in as the organisers')
  local out = { { 0, 0, (W.raw.pointW or 1) * M.POINT_W } }
  for _, h in ipairs(W.raw.hints or {}) do
    local x, y, w = h[1] or h.x, h[2] or h.y, h[3] or h.w or 1
    local same
    for _, o in ipairs(out) do if len(o[1] - x, o[2] - y) < 5 then same = o break end end
    if same then same[3] = max(same[3], w) else out[#out + 1] = { x, y, w } end
  end
  W.hints = out
  return out
end
local function hitsOf(W, poly)
  local n = 0
  for _, h in ipairs(hintsOf(W)) do
    if polyDist(poly, h[1], h[2]) <= M.HINT_HIT_M then n = n + h[3] end
  end
  return n
end
-- the nearest of the point and the organiser's points to a polygon
local function siteDist(W, poly)
  local d = math.huge
  for _, h in ipairs(hintsOf(W)) do d = min(d, polyDist(poly, h[1], h[2])) end
  return d
end

local function wholeLot(W, lot, purpose, cands)
  tick()
  local c = { kind = 'lot', rect = lot.R, poly = lot.poly, whole = true, trees = 0, slope = 0 }
  c.dist = siteDist(W, lot.poly)
  if c.dist > M.RADIUS_M then c.why = 'too far from the point' add(cands, c) return end
  -- the cars' places that are clear (no building, no tree, not across a road the game keeps); a service park's
  -- crews are on its grid (below)
  local slots = {}
  for _, s in ipairs(purpose == 'parc' and slotsOf(lot.stalls, 1) or {}) do
    local r = slotRect(s)
    local bad = false
    for _, poly in ipairs(gridNear(W.bGrid, r, 0)) do
      if polyHits(r, poly, 0.2) then bad = true break end
    end
    if not bad then
      for _, t in ipairs(gridNear(W.tGrid, r, 0)) do
        if inside(r, t[1], t[2]) then bad = true break end
      end
    end
    if not bad then slots[#slots + 1] = s end
  end
  c.crews, c.capacity = #slots, #slots
  if purpose == 'parc' and #slots < M.MIN_CARS then
    c.why = string.format('too small (%d cars)', #slots) add(cands, c) return
  end
  -- the ground over the whole lot
  local why, slope = groundOf(W, lot.R, M.MAX_LOT_SLOPE, M.MAX_LOT_BUMP_M)
  if why then c.why = why c.slope = slope add(cands, c) return end
  c.slope = slope
  local ents = entrancesOf(W, lot)
  if #ents == 0 then c.why = 'no road to it' add(cands, c) return end
  c.entIn = ents[1]
  for i = 2, #ents do
    if len(ents[i].x - c.entIn.x, ents[i].y - c.entIn.y) >= M.SEPARATE_M then c.entOut = ents[i] break end
  end
  c.combined = c.entOut == nil
  c.entOut = c.entOut or c.entIn
  c.slots = slots
  if purpose ~= 'parc' then
    c.grid = gridPlan(W, lot.R, lot.poly, 'lot', ents, lot)
    c.crews, c.capacity = c.grid.count, c.grid.count
    if c.grid.count < M.MIN_CREWS then
      c.why = string.format('too small (%d crews)', c.grid.count) add(cands, c) return
    end
  end
  c.hits = hitsOf(W, lot.poly)
  -- (theirs: one of the organisers' points in it by GPS, not a guess from an address)
  c.org = 0
  for _, h in ipairs(hintsOf(W)) do
    if h[3] >= M.POINT_W and polyDist(lot.poly, h[1], h[2]) <= M.HINT_HIT_M then c.org = c.org + 1 end
  end
  c.entrances = ents
  add(cands, c)
end

-- A parc exposé on a lot: the field's cars in one line, as along a street. The places are taken an aisle at a time
-- (the rows either side of it, in order along it), from the aisle nearest the way in, then on into the
-- aisle whose end is nearest where the last one ended, until the field is placed.
M.PARC_AISLE_M = 3          -- an aisle's middle this far in front of its places' fronts
M.PARC_AISLE_GAP_M = 8      -- a gap this long along an aisle ends it
M.PARC_ANGLE = 0.1          -- rows within this many radians of each other's way: the same way
M.PARC_ACROSS_M = 1.5       -- and their aisles' middles within this of each other: one aisle
M.PARC_RUN_MIN = 4          -- an aisle with fewer places than this taken only when nothing longer is left
local function parcLineOf(slots, from, cars)
  -- (each place's aisle point, and its row's way along, as an angle modulo pi)
  local info = {}
  for _, sl in ipairs(slots) do
    local ax, ay = sl.x + sl.fx * (M.STALL_D / 2 + M.PARC_AISLE_M), sl.y + sl.fy * (M.STALL_D / 2 + M.PARC_AISLE_M)
    info[#info + 1] = { s = sl, ax = ax, ay = ay, ang = math.atan2(sl.fx, -sl.fy) % math.pi }
  end
  table.sort(info, function(p, q)
    if p.ang ~= q.ang then return p.ang < q.ang end
    if p.ax ~= q.ax then return p.ax < q.ax end
    return p.ay < q.ay
  end)
  -- (one aisle: the same way, and across it from its first place within PARC_ACROSS_M, measured the first one's way)
  local groups = {}
  for _, p in ipairs(info) do
    local g
    for _, q in ipairs(groups) do
      local da = abs(p.ang - q.ang) % math.pi
      if min(da, math.pi - da) <= M.PARC_ANGLE then
        -- (across from the nearest of its places so far: a long row that drifts a little stays one)
        local nq, nd
        for _, o in ipairs(q.list) do
          local d = len(o.ax - p.ax, o.ay - p.ay)
          if not nd or d < nd then nq, nd = o, d end
        end
        if nq and abs(-q.dy * (p.ax - nq.ax) + q.dx * (p.ay - nq.ay)) <= M.PARC_ACROSS_M then g = q break end
      end
    end
    if not g then
      g = { ang = p.ang, dx = math.cos(p.ang), dy = math.sin(p.ang), x0 = p.ax, y0 = p.ay, list = {} }
      groups[#groups + 1] = g
    end
    p.t = g.dx * (p.ax - g.x0) + g.dy * (p.ay - g.y0)
    table.insert(g.list, p)
  end
  local runs = {}
  for _, g in ipairs(groups) do
    table.sort(g.list, function(p, q) return p.t < q.t end)
    local cur = {}
    for i, p in ipairs(g.list) do
      if i > 1 and p.t - g.list[i - 1].t > M.PARC_AISLE_GAP_M then runs[#runs + 1] = cur cur = {} end
      cur[#cur + 1] = p
    end
    runs[#runs + 1] = cur
  end
  -- (aisle by aisle, each from its end nearer where the line got to; a stub only when nothing longer is left)
  local out, used, px, py = {}, {}, from[1], from[2]
  while #out < cars do
    local best, bd, rev
    for pass = 1, 2 do
      for i, run in ipairs(runs) do
        if not used[i] and (pass == 2 or #run >= M.PARC_RUN_MIN) then
          local a, b = run[1], run[#run]
          local da, db = len(a.ax - px, a.ay - py), len(b.ax - px, b.ay - py)
          if not bd or min(da, db) < bd then best, bd, rev = i, min(da, db), db < da end
        end
      end
      if best then break end
    end
    if not best then break end
    used[best] = true
    local run = runs[best]
    for q = 1, #run do
      local p = run[rev and #run - q + 1 or q]
      if #out < cars then out[#out + 1] = p.s end
      px, py = p.ax, p.ay
    end
  end
  return out
end
-- (a place with none beside it in its row, as where the way through took the rest: last, only if the field needs it)
local function parcLine(slots, from, cars)
  local main, lone = {}, {}
  for _, sl in ipairs(slots) do
    local alone = true
    for _, o in ipairs(slots) do
      if o ~= sl and len(o.x - sl.x, o.y - sl.y) <= max(M.ROW_GAP_M, sl.w or M.STALL_W) + 0.5 then alone = false break end
    end
    if alone then lone[#lone + 1] = sl else main[#main + 1] = sl end
  end
  local out = parcLineOf(main, from, cars)
  if #out < cars and #lone > 0 then
    local last = out[#out]
    for _, sl in ipairs(parcLineOf(lone, last and { last.x, last.y } or from, cars - #out)) do out[#out + 1] = sl end
  end
  return out
end
M._parcLine = parcLine

-- every prop of a whole lot: its crews' places filled, yours the one nearest the way from in to out
local function lotLayout(c, purpose, cars, W)
  local items, stops = {}, {}
  local ei, eo = c.entIn, c.entOut
  local function put(kind, x, y, dx, dy, extra)
    local it = { kind = kind, x = x, y = y, dx = dx, dy = dy }
    for k, v in pairs(extra or {}) do it[k] = v end
    items[#items + 1] = it
  end
  -- boards: either side of the way in, a few metres into the lot, facing in
  local function boards(kind, e)
    local ix, iy = c.rect.cx - e.x, c.rect.cy - e.y
    local l = max(1e-6, len(ix, iy))
    ix, iy = ix / l, iy / l
    -- (where a driveway or aisle comes in here: along it, so the boards stand either side of it)
    if W then
      local bd
      for _, p in ipairs(gridNear(W.accessGrid, rect(e.x, e.y, 1, 0, 4, 4), 0)) do
        local d = segDist(e.x, e.y, p[1], p[2], p[3], p[4])
        local dx, dy = p[3] - p[1], p[4] - p[2]
        local pl = len(dx, dy)
        if d <= 3 and pl > 0 and (not bd or d < bd) then
          dx, dy = dx / pl, dy / pl
          if dx * ix + dy * iy < 0 then dx, dy = -dx, -dy end
          if dx * ix + dy * iy > 0.3 then bd, ix, iy = d, dx, dy end
        end
      end
    end
    -- (4 m in, or further in until the boards and the way between them stand clear of trees and buildings)
    local function clearAt(x, y)
      if not W then return true end
      local box = rect(x, y, 1, 0, 1.5, 1.5)
      for _, t in ipairs(gridNear(W.tGrid, box, 0)) do
        if len(t[1] - x, t[2] - y) < M.TREE_R_M + 0.5 then return false end
      end
      for _, poly in ipairs(gridNear(W.bGrid, box, 0)) do
        if inPoly(poly, x, y) or polyDist(poly, x, y) < 1 then return false end
      end
      return true
    end
    local bx, by = e.x + ix * 4, e.y + iy * 4
    for k = 0, 4 do
      local x, y = e.x + ix * (4 + 2 * k), e.y + iy * (4 + 2 * k)
      if clearAt(x, y) and clearAt(x - iy * 3.5, y + ix * 3.5) and clearAt(x + iy * 3.5, y - ix * 3.5) then
        bx, by = x, y
        break
      end
    end
    put(kind, bx - iy * 3.5, by + ix * 3.5, ix, iy)
    put(kind, bx + iy * 3.5, by - ix * 3.5, ix, iy)
    return { bx, by }
  end
  if c.combined then
    stops.inAt = boards('tcInOut', ei)
    stops.outAt = stops.inAt
  else
    stops.inAt = boards('tcIn', ei)
    stops.outAt = boards('tcOut', eo)
  end
  -- (crews' places clear of the boards: the way in and out stays open)
  local keep = {}
  c.allSlots = c.allSlots or c.slots               -- (laid out again the other way round: from all of them)
  for _, s in ipairs(c.allSlots) do
    local far = true
    for _, at_ in ipairs({ stops.inAt, stops.outAt }) do
      if len(s.x - at_[1], s.y - at_[2]) < M.BOARD_CLEAR_M then far = false end
    end
    if far then keep[#keep + 1] = s end
  end
  if purpose == 'parc' then keep = parcLine(keep, stops.inAt, cars) end
  c.slots = keep
  local blocks = {}
  local best, bd
  for i, s in ipairs(c.slots) do
    local d = len(s.x - stops.inAt[1], s.y - stops.inAt[2]) + len(s.x - stops.outAt[1], s.y - stops.outAt[2])
    if not bd or d < bd then best, bd = i, d end
  end
  for i, s in ipairs(c.slots) do
    local own = i == best
    local tx, ty = s.x + s.fx * (M.STALL_D / 2 - M.TENT_D / 2), s.y + s.fy * (M.STALL_D / 2 - M.TENT_D / 2)
    if purpose == 'parc' then
      put('car', s.x, s.y, s.fx, s.fy, { own = own })
    else
      put('tent', tx, ty, -s.fx, -s.fy, { own = own })
    end
    if own then
      stops.bay = rect(s.x, s.y, s.fx, s.fy, M.BAY_D / 2, M.BAY_W / 2)
      put('bay', s.x, s.y, s.fx, s.fy)
    else
      blocks[#blocks + 1] = slotRect(s)
    end
  end
  -- the warning before the way in: on the road, WARN_M before the turn in (away from the lot)
  local ox, oy = ei.rx - c.rect.cx, ei.ry - c.rect.cy
  local l = max(1e-6, len(ox, oy))
  put('tcWarnIn', ei.rx + ox / l * M.WARN_M, ei.ry + oy / l * M.WARN_M, -ox / l, -oy / l)
  -- the one before the way out: in the lot, between your place and the boards
  local bx, by = stops.bay and stops.bay.cx or c.rect.cx, stops.bay and stops.bay.cy or c.rect.cy
  local wx, wy = stops.outAt[1] - bx, stops.outAt[2] - by
  local wl = len(wx, wy)
  if wl > 20 and not c.combined then                 -- (a combined control's would be passed on the way in too)
    put('tcWarnOut', stops.outAt[1] - wx / wl * 15, stops.outAt[2] - wy / wl * 15, wx / wl, wy / wl)
  end
  local lane = { { ei.rx, ei.ry }, { ei.x, ei.y }, { bx, by }, { eo.x, eo.y }, { eo.rx, eo.ry } }
  return { items = items, lane = lane, stops = stops, slots = #c.slots, combined = c.combined, purpose = purpose,
    blocks = blocks, ends = { { ei.rx, ei.ry }, { eo.rx, eo.ry } } }
end

local function scoreOf(W, c)
  local cost = (W.purpose == 'parc' and M.KIND_COST_PARC or M.KIND_COST)[c.kind] or 100
  -- a parc exposé: room for the whole field matters, not more than it
  local short = 0
  if W.purpose ~= 'parc' then
    -- a service park: room for the whole field's crews (a street's tents along one verge)
    local cap = c.capacity
    if c.kind == 'street' then cap = streetLayout(c.rect, c.road.half or 3, 'service').slots end
    short = max(0, W.cars - (cap or 0)) * M.SHORT_W_SERVICE
  else
    local cap = c.capacity
    if c.kind == 'street' then
      cap = parcStreetLayout(c.rect, c.road.half or 3, math.huge, c.gaps, W).slots   -- (only the places clear of trees)
    elseif not cap then                               -- (a yard: two lines of cars)
      cap = 2 * (floor((2 * c.rect.hl - 2 * M.END_M - 12) / M.CAR_SLOT_M) + 1)
    end
    c.capacity = cap
    short = max(0, W.cars - cap) * M.SHORT_W
  end
  if not c.whole then
    -- (the organiser's points in it count here too, the stop's own point aside: that is what the distance is from)
    c.hits = 0
    local corners = M.corners(c.rect)
    for i, h in ipairs(hintsOf(W)) do
      if i > 1 and polyDist(corners, h[1], h[2]) <= M.HINT_HIT_M then c.hits = c.hits + h[3] end
    end
  end
  -- (a service park on the lot the organisers put it in stays there, whatever room it has for the field: Aidan,
  -- 2026-12-03. Theirs: their stop's point in it, or one of their other places' by GPS, not a guess from an address)
  if W.purpose ~= 'parc' and c.whole and (c.org or 0) > 0 then
    short = short / M.SHORT_W_SERVICE * M.SHORT_W_ORGANISED      -- (between two of theirs, the roomier)
  end
  if c.whole then
    return cost + c.dist - c.entIn.rank * M.ROAD_W - c.hits * M.HINT_W
      + (c.slope or 0) * 100 * M.SLOPE_COST + short
  end
  local s = cost + len(c.rect.cx, c.rect.cy) + c.trees * M.TREE_COST + (c.slope or 0) * 100 * M.SLOPE_COST
  s = s - c.hits * M.HINT_W + short
  if c.small then s = s + M.SMALL_COST end
  if c.kind == 'yard' then
    for _, p in ipairs(W.raw.parks or {}) do
      local x, y = p[1] or p.x, p[2] or p.y
      if len(c.rect.cx - x, c.rect.cy - y) <= M.PARK_NEAR_M then s = s - M.PARK_BONUS_M c.nearPark = true break end
    end
  end
  return s
end

------------------------------------------------------------------------------------------ the park


------------------------------------------------------------------------------------------ the way through

-- The route a car drives: from the road to the Service in boards, into your place, out past the Service out boards
-- and back onto the road, found on a grid of ROUTE_CELL_M over the park and round it. Roads, driveways and the lot's
-- own aisles cost their length, the rest of the lot (its stalls) LOT_COST times it, open ground OFFROAD_COST times
-- it, so a way keeps to the aisles; buildings, water, trees and the other crews' places are walls, kept CLEAR_M off
-- (half a car and a little). Points on a way are put on its middle line. nil when there is no way.
M.ROUTE_CELL_M = 1.5
M.ROUTE_TRIES = 25          -- the best this many spots tried for a way through, in order
M.ROUTE_PAD_M = 40          -- the grid this far round the park and the ends
M.OFFROAD_COST = 6
M.PARK_GROW_M = 1.5
M.BOARD_ROOM_M = 8
M.LANE_KEEP_M = 1.3         -- a whole lot's places this near its way through left empty (half a car and a bit)
M.ACCESS_GRASS_M = 30       -- each way between the road and the park: this much grass allowed (no driveway mapped)
M.MAX_OFFROAD_M = 8         -- a way through with more than this over the grass: only if nothing else has one
M.LOT_COST = 4
M.SNAP_M = 3            -- a point this near a way's middle line is put on it
M.CLEAR_M = 1.2
M.TREE_R_M = 1.0

local function routeOf(W, best, layout)
  tick()
  local ends = layout.ends
  local stops = layout.stops
  if not ends or not stops.bay then return nil end
  local pts = { ends[1], ends[2], { stops.bay.cx, stops.bay.cy } }
  for _, q in ipairs(M.corners(best.rect)) do pts[#pts + 1] = q end
  local x0, y0, x1, y1 = bboxOf(pts)
  local C, P = M.ROUTE_CELL_M, M.ROUTE_PAD_M
  x0, y0, x1, y1 = x0 - P, y0 - P, x1 + P, y1 + P
  local nx, ny = floor((x1 - x0) / C) + 1, floor((y1 - y0) / C) + 1
  local function cx(i) return x0 + (i + 0.5) * C end
  local function cy(j) return y0 + (j + 0.5) * C end
  local function id(i, j) return j * nx + i end
  -- what each cell is: 0 open ground, 1 the lot's paving, 2 a way (road, driveway, aisle), -1 a wall
  local g = {}
  local area = best.poly
  local inPark = area and function(x, y) return inPoly(area, x, y) end or function(x, y) return inside(best.rect, x, y) end
  local park = {}       -- (the park's own cells, and PARK_GROW_M round them: from the boards in to the boards out, the
                        -- way stays in the park, not out on the road and back in by another gate)
  for j = 0, ny - 1 do
    for i = 0, nx - 1 do
      local k = id(i, j)
      g[k] = inPark(cx(i), cy(j)) and 1 or 0
      if g[k] == 1 then park[k] = true end
    end
  end
  do
    local r = floor(M.PARK_GROW_M / C + 0.5)
    local grown = {}
    for k in pairs(park) do
      local i, j = k % nx, floor(k / nx)
      for di = -r, r do
        for dj = -r, r do
          local i2, j2 = i + di, j + dj
          if i2 >= 0 and j2 >= 0 and i2 < nx and j2 < ny then grown[id(i2, j2)] = true end
        end
      end
    end
    -- (and round the boards, which stand just inside the way in, wherever the outline runs)
    local rb = floor(M.BOARD_ROOM_M / C + 0.5)
    for _, at_ in ipairs({ stops.inAt, stops.outAt }) do
      if at_ then
        local ci, cj = floor((at_[1] - x0) / C), floor((at_[2] - y0) / C)
        for di = -rb, rb do
          for dj = -rb, rb do
            local i2, j2 = ci + di, cj + dj
            if i2 >= 0 and j2 >= 0 and i2 < nx and j2 < ny and di * di + dj * dj <= rb * rb then grown[id(i2, j2)] = true end
          end
        end
      end
    end
    park = grown
  end
  local box = rect((x0 + x1) / 2, (y0 + y1) / 2, 1, 0, (x1 - x0) / 2, (y1 - y0) / 2)
  local function stampSeg(ax, ay, bx, by, half, v)
    local l = max(1e-6, len(bx - ax, by - ay))
    local steps = floor(l / (C / 2)) + 1
    local r = floor(half / C + 0.5)
    for k = 0, steps do
      local x, y = ax + (bx - ax) * k / steps, ay + (by - ay) * k / steps
      local ci, cj = floor((x - x0) / C), floor((y - y0) / C)
      for di = -r, r do
        for dj = -r, r do
          local i, j = ci + di, cj + dj
          if i >= 0 and j >= 0 and i < nx and j < ny and len(cx(i) - x, cy(j) - y) <= half + C / 2 then
            local k2 = id(i, j)
            if g[k2] ~= -1 then g[k2] = v end
          end
        end
      end
    end
  end
  -- roads and driveways: paving
  local ways = gridNear(W.accessGrid, box, 0)
  for _, p in ipairs(ways) do stampSeg(p[1], p[2], p[3], p[4], 2.5, 2) end
  for _, p in ipairs(gridNear(W.roadGrid, box, 0)) do stampSeg(p[1], p[2], p[3], p[4], p.road.half or 3, 2); ways[#ways + 1] = p end
  -- (and the park's own: a service grid's lanes, cross streets and ways in)
  for _, p in ipairs(layout.ways or {}) do stampSeg(p[1], p[2], p[3], p[4], p.half or 3, 2); ways[#ways + 1] = p end
  -- walls, grown by CLEAR_M so the car's middle keeps clear of them
  local function wallRect(r)
    local grown = rect(r.cx, r.cy, r.ux, r.uy, r.hl + M.CLEAR_M, r.hw + M.CLEAR_M)
    local bx0, by0, bx1, by1 = bboxOf(M.corners(grown))
    for j = max(0, floor((by0 - y0) / C)), min(ny - 1, floor((by1 - y0) / C)) do
      for i = max(0, floor((bx0 - x0) / C)), min(nx - 1, floor((bx1 - x0) / C)) do
        if inside(grown, cx(i), cy(j)) then g[id(i, j)] = -1 end
      end
    end
  end
  for _, b in ipairs(layout.blocks or {}) do wallRect(b) end
  for _, poly in ipairs(gridNear(W.bGrid, box, 0)) do
    local bx0, by0, bx1, by1 = bboxOf(poly)
    for j = max(0, floor((by0 - M.CLEAR_M - y0) / C)), min(ny - 1, floor((by1 + M.CLEAR_M - y0) / C)) do
      for i = max(0, floor((bx0 - M.CLEAR_M - x0) / C)), min(nx - 1, floor((bx1 + M.CLEAR_M - x0) / C)) do
        local x, y = cx(i), cy(j)
        if inPoly(poly, x, y) or polyDist(poly, x, y) <= M.CLEAR_M then g[id(i, j)] = -1 end
      end
    end
  end
  for _, t in ipairs(gridNear(W.tGrid, box, 0)) do
    local r = M.TREE_R_M + M.CLEAR_M
    for j = max(0, floor((t[2] - r - y0) / C)), min(ny - 1, floor((t[2] + r - y0) / C)) do
      for i = max(0, floor((t[1] - r - x0) / C)), min(nx - 1, floor((t[1] + r - x0) / C)) do
        if len(cx(i) - t[1], cy(j) - t[2]) <= r then g[id(i, j)] = -1 end
      end
    end
  end
  -- (water row by row: where each row crosses the outline, the cells between in and out; a lake's outline is long)
  for _, wt in ipairs(W.waters) do
    if wt.x1 >= x0 and wt.x0 <= x1 and wt.y1 >= y0 and wt.y0 <= y1 then
      local poly, n = wt.poly, #wt.poly
      for j = 0, ny - 1 do
        local y = cy(j)
        if y >= wt.y0 and y <= wt.y1 then
          local xs = {}
          for e = 1, n do
            local a, b = poly[e], poly[e % n + 1]
            if (a[2] > y) ~= (b[2] > y) then xs[#xs + 1] = a[1] + (y - a[2]) * (b[1] - a[1]) / (b[2] - a[2]) end
          end
          table.sort(xs)
          for q = 1, #xs - 1, 2 do
            for i = max(0, floor((xs[q] - x0) / C)), min(nx - 1, floor((xs[q + 1] - x0) / C)) do
              local x = cx(i)
              if x >= xs[q] and x <= xs[q + 1] then g[id(i, j)] = -1 end
            end
          end
        end
      end
    end
  end
  -- your own place is open to you (its middle, as the car stops there)
  local bay = stops.bay
  local function cellOf(x, y)
    return max(0, min(nx - 1, floor((x - x0) / C))), max(0, min(ny - 1, floor((y - y0) / C)))
  end
  do
    local open = rect(bay.cx, bay.cy, bay.ux, bay.uy, bay.hl, bay.hw)
    local bx0, by0, bx1, by1 = bboxOf(M.corners(open))
    for j = max(0, floor((by0 - y0) / C)), min(ny - 1, floor((by1 - y0) / C)) do
      for i = max(0, floor((bx0 - x0) / C)), min(nx - 1, floor((bx1 - x0) / C)) do
        if inside(open, cx(i), cy(j), -C / 2) then g[id(i, j)] = 1 end
      end
    end
  end
  -- A* over 8 neighbours
  local function astar(ax, ay, bx, by, within)
    local si, sj = cellOf(ax, ay)
    local ti, tj = cellOf(bx, by)
    local s, t = id(si, sj), id(ti, tj)
    if g[s] == -1 then g[s] = 2 end                      -- (the ends: on a road, so open)
    if g[t] == -1 then g[t] = 2 end
    local dist, from, done = { [s] = 0 }, {}, {}
    local heap = { { len(ti - si, tj - sj) * C, s } }
    local function push(e)
      heap[#heap + 1] = e
      local k = #heap
      while k > 1 do
        local p = floor(k / 2)
        if heap[p][1] <= heap[k][1] then break end
        heap[p], heap[k] = heap[k], heap[p]
        k = p
      end
    end
    local function pop()
      local top = heap[1]
      local last = heap[#heap]
      heap[#heap] = nil
      if #heap > 0 then
        heap[1] = last
        local k = 1
        while true do
          local l, r, m = 2 * k, 2 * k + 1, k
          if heap[l] and heap[l][1] < heap[m][1] then m = l end
          if heap[r] and heap[r][1] < heap[m][1] then m = r end
          if m == k then break end
          heap[m], heap[k] = heap[k], heap[m]
          k = m
        end
      end
      return top
    end
    while #heap > 0 do
      local top = pop()
      tick()
      local k = top[2]
      if k == t then break end
      if not done[k] then
        done[k] = true
        local i, j = k % nx, floor(k / nx)
        for di = -1, 1 do
          for dj = -1, 1 do
            if di ~= 0 or dj ~= 0 then
              local i2, j2 = i + di, j + dj
              if i2 >= 0 and j2 >= 0 and i2 < nx and j2 < ny then
                local k2 = id(i2, j2)
                local v = g[k2]
                if v ~= -1 and not done[k2] and (not within or within[k2]) then
                  local step = ((di ~= 0 and dj ~= 0) and 1.4142 or 1) * C * (v == 2 and 1 or v == 1 and M.LOT_COST or M.OFFROAD_COST)
                  local nd = dist[k] + step
                  if not dist[k2] or nd < dist[k2] then
                    dist[k2], from[k2] = nd, k
                    push({ nd + len(ti - i2, tj - j2) * C, k2 })
                  end
                end
              end
            end
          end
        end
      end
    end
    if not dist[t] then return nil end
    local cells = {}
    local k = t
    while k do
      table.insert(cells, 1, k)
      k = from[k]
    end
    return cells
  end
  -- road, past the Service in boards, into your place, past the Service out boards, road
  local stopsAt = { { ends[1][1], ends[1][2] } }
  if stops.inAt then stopsAt[#stopsAt + 1] = stops.inAt end
  stopsAt[#stopsAt + 1] = { bay.cx, bay.cy }
  if stops.outAt then stopsAt[#stopsAt + 1] = stops.outAt end
  stopsAt[#stopsAt + 1] = { ends[2][1], ends[2][2] }
  local legs = {}
  for q = 1, #stopsAt - 1 do
    local mid = q > 1 and q < #stopsAt - 1             -- (from the boards in to the boards out)
    -- (a service grid's: along its lanes, as laid out)
    local given = mid and layout.mid and layout.mid[q - 1]
    local leg = given and { pts = given } or astar(stopsAt[q][1], stopsAt[q][2], stopsAt[q + 1][1], stopsAt[q + 1][2],
      mid and park or nil)
    if not leg then return nil end
    legs[#legs + 1] = leg
  end
  -- the cells as a line, straightened where a straight line stays on the same kind of ground with no wall
  local function clear(a, b)
    local ai, aj, bi, bj = a % nx, floor(a / nx), b % nx, floor(b / nx)
    local n = max(abs(bi - ai), abs(bj - aj)) * 2
    local kind = g[a]
    for q = 1, n do
      local i = floor(ai + (bi - ai) * q / n + 0.5)
      local j = floor(aj + (bj - aj) * q / n + 0.5)
      local v = g[id(i, j)]
      if v == -1 or v ~= kind then return false end
    end
    return true
  end
  local out, offroad, total, onLot, grass = {}, 0, 0, 0, 0
  for li, cells in ipairs(legs) do
    if cells.pts then
      for qi, p in ipairs(cells.pts) do
        if not (li > 1 and qi == 1) then out[#out + 1] = { p[1], p[2] } end
        if qi > 1 then total = total + len(p[1] - cells.pts[qi - 1][1], p[2] - cells.pts[qi - 1][2]) end
      end
    else
      local keep = { cells[1] }
      local a = 1
      while a < #cells do
        local b = #cells
        while b > a + 1 and not clear(cells[a], cells[b]) do b = b - 1 end
        keep[#keep + 1] = cells[b]
        a = b
      end
      for qi, k in ipairs(keep) do
        if not (li > 1 and qi == 1) then
          local x, y = cx(k % nx), cy(floor(k / nx))
          -- (on a way, and not one of the stops: onto the way's middle line)
          if g[k] == 2 and qi > 1 and qi < #keep then
            local bd, ox, oy = M.SNAP_M, x, y
            for _, w in ipairs(ways) do
              local d, px, py = segDist(ox, oy, w[1], w[2], w[3], w[4])
              if d < bd then bd, x, y = d, px, py end
            end
          end
          out[#out + 1] = { x, y }
        end
      end
      local legOff = 0
      for q = 2, #cells do
        local a1, b1 = cells[q - 1], cells[q]
        local l = len((b1 % nx) - (a1 % nx), floor(b1 / nx) - floor(a1 / nx)) * C
        total = total + l
        if g[b1] == 0 then offroad, legOff = offroad + l, legOff + l elseif g[b1] == 1 then onLot = onLot + l end
      end
      -- (from the road in and out to it: a lot's edge short of the road where the map has no driveway is allowed)
      local endLeg = li == 1 or li == #legs
      grass = grass + (endLeg and max(0, legOff - M.ACCESS_GRASS_M) or legOff)
    end
  end
  out[1] = { ends[1][1], ends[1][2] }
  out[#out] = { ends[2][1], ends[2][2] }
  return { pts = out, len = total, offroad = offroad, onLot = onLot, grass = grass }
end
M._routeOf = routeOf

------------------------------------------------------------------------------------------ by road to and from it

-- The roads as a graph: their points, joined where two roads share one (KEY_M apart at most), each edge its length.
-- Where the cars come from and go to (opts.from, opts.to: the stage before and the one after, in metres from the
-- point, however far) is a gate: the graph's point nearest it on a through road. A park is used only when its
-- Service in can be reached by road from every gate it is come to from and its Service out leads by road to every
-- gate it leaves for, neither way through the park itself; without gates, both must lead out of the map
-- (OPEN_M from the point). Where the other way round is shorter, the park is turned round.
M.KEY_M = 0.5
M.GATE_M = 450            -- gates within this of the point (the map round it; a long road's far end is not)
M.STEP_M = 8             -- the graph has a point this often along a road
M.JOIN_M = 1.5            -- a road's loose end this near another road joins it
M.OPEN_M = 250
M.MISS_COST = 1e6          -- (a gate missed, where none can be met: worse than any way round)
M.END_SNAP_M = 30            -- a control's road point: the graph's nearest point outside the park, this near
M.GATE_SKIP = { service = true, track = true, unknown = true, driveway = true, parking_aisle = true }

-- a whole lot's way through its crews: an aisle in it, or any way but a big road more than EDGE_M inside its outline
-- (a road along an L-shaped lot's edge, which its outline may take in, stays open)
M.EDGE_M = 3
function M.deepIn(c, n)
  if n.lotWay then return true end
  if n.big then return false end
  return inPoly(c.poly, n[1], n[2]) and edgeDist(c.poly, n[1], n[2]) > M.EDGE_M
end

-- inside the park: a whole lot by its outline (an L-shaped lot's rectangle takes in the road round it), else its
-- rectangle and a metre round it
function M.inParkOf(c, x, y)
  if c.whole and c.poly then return inPoly(c.poly, x, y) end
  return inside(c.rect, x, y, -1)
end

local function graphOf(W)
  if W.graph then return W.graph end
  local nodes, adj, byKey = {}, {}, {}
  local function node(x, y, main, lotWay, big)
    local k = floor(x / M.KEY_M + 0.5) .. ',' .. floor(y / M.KEY_M + 0.5)
    local i = byKey[k]
    if not i then
      i = #nodes + 1
      nodes[i] = { x, y }
      adj[i] = {}
      byKey[k] = i
    end
    if main then nodes[i].main = true end
    if lotWay then nodes[i].lotWay = true end
    if big then nodes[i].big = true end
    return i
  end
  for _, rd in ipairs(W.raw.access or W.raw.roads or {}) do
    local cls, sub = rd.class or 'unknown', rd.subclass or ''
    if not M.NOT_ROADS[cls] and not M.NOT_ROADS[sub] then
      local main = not M.GATE_SKIP[cls] and not M.GATE_SKIP[sub]
      local lotWay = M.LOT_ROADS[sub]              -- (a lot's aisles; its driveways are the ways in)
      local big = M.BIG_ROADS[cls] or cls == 'primary' or cls == 'secondary'
      local prev
      local function link(i)
        if prev and prev ~= i then
          local l = len(nodes[i][1] - nodes[prev][1], nodes[i][2] - nodes[prev][2])
          adj[prev][#adj[prev] + 1] = { i, l }
          adj[i][#adj[i] + 1] = { prev, l }
        end
        prev = i
      end
      for qi, q in ipairs(rd.pts) do
        -- (a point every STEP_M at most along it: a country road's points can be far apart)
        local p0 = rd.pts[qi - 1]
        if p0 then
          local k = floor(len(q[1] - p0[1], q[2] - p0[2]) / M.STEP_M)
          for j = 1, k do
            local t = j / (k + 1)
            link(node(p0[1] + (q[1] - p0[1]) * t, p0[2] + (q[2] - p0[2]) * t, main, lotWay, big))
          end
        end
        link(node(q[1], q[2], main, lotWay, big))
      end
    end
  end
  -- (a road that ends on another between two of its points, with no point shared: joined to that edge's ends)
  local eg = grid()
  for u, es in ipairs(adj) do
    for _, e in ipairs(es) do
      if u < e[1] then
        local a, b = nodes[u], nodes[e[1]]
        gridAdd(eg, min(a[1], b[1]), min(a[2], b[2]), max(a[1], b[1]), max(a[2], b[2]), { u, e[1] })
      end
    end
  end
  local joins = {}
  for i, n in ipairs(nodes) do
    if #adj[i] == 1 then
      local best, bd
      for _, e in ipairs(gridNear(eg, rect(n[1], n[2], 1, 0, M.JOIN_M, M.JOIN_M), 0)) do
        if e[1] ~= i and e[2] ~= i and e[1] ~= adj[i][1][1] and e[2] ~= adj[i][1][1] then
          local a, b = nodes[e[1]], nodes[e[2]]
          local d = segDist(n[1], n[2], a[1], a[2], b[1], b[2])
          if d <= M.JOIN_M and (not bd or d < bd) then best, bd = e, d end
        end
      end
      if best then joins[#joins + 1] = { i, best } end
    end
  end
  for _, j in ipairs(joins) do
    local i = j[1]
    for _, v in ipairs(j[2]) do
      local l = len(nodes[i][1] - nodes[v][1], nodes[i][2] - nodes[v][2])
      adj[i][#adj[i] + 1] = { v, l }
      adj[v][#adj[v] + 1] = { i, l }
    end
  end
  -- (the pieces it falls into, by their points within GATE_M: a gate only on the biggest, as a road cut off at the
  -- map's edge leads nowhere)
  local comp, sizes, big = {}, {}, nil
  for i = 1, #nodes do
    if not comp[i] then
      local c = #sizes + 1
      local stack, n = { i }, 0
      comp[i] = c
      while #stack > 0 do
        local u = stack[#stack]
        stack[#stack] = nil
        if len(nodes[u][1], nodes[u][2]) <= M.GATE_M then n = n + 1 end
        for _, e in ipairs(adj[u]) do
          if not comp[e[1]] then comp[e[1]] = c stack[#stack + 1] = e[1] end
        end
      end
      sizes[c] = n
      if not big or n > sizes[big] then big = c end
    end
  end
  W.graph = { nodes = nodes, adj = adj, comp = comp, big = big }
  return W.graph
end

-- the shortest way by road from node s to each node, never through a node `shut` holds or an edge `cut` does
-- (cut[u][v]): dist[node]
local function dijkstra(G, s, shut, cut)
  local dist, done, prev = { [s] = 0 }, {}, {}
  local heap = { { 0, s } }
  while #heap > 0 do
    tick()
    local top = heap[1]
    local last = heap[#heap]
    heap[#heap] = nil
    if #heap > 0 then
      heap[1] = last
      local k = 1
      while true do
        local l, r, m = 2 * k, 2 * k + 1, k
        if heap[l] and heap[l][1] < heap[m][1] then m = l end
        if heap[r] and heap[r][1] < heap[m][1] then m = r end
        if m == k then break end
        heap[m], heap[k] = heap[k], heap[m]
        k = m
      end
    end
    local d, u = top[1], top[2]
    if not done[u] then
      done[u] = true
      for _, e in ipairs(G.adj[u]) do
        local v = e[1]
        if not shut[v] and not (cut[u] and cut[u][v]) then
          local nd = d + e[2]
          if not dist[v] or nd < dist[v] then
            dist[v], prev[v] = nd, u
            heap[#heap + 1] = { nd, v }
            local k = #heap
            while k > 1 do
              local p2 = floor(k / 2)
              if heap[p2][1] <= heap[k][1] then break end
              heap[p2], heap[k] = heap[k], heap[p2]
              k = p2
            end
          end
        end
      end
    end
  end
  return dist, prev
end

-- the gate for a place the cars come from or go to: its nearest point on a through road (any road, if none)
local function gateOf(W, p)
  local G = graphOf(W)
  local best, bd
  -- (first a through road near the map's edge, where the road on to the stage leaves it; then any; a stage end
  -- inside the map: its nearest point)
  local inMap = len(p[1], p[2]) <= M.GATE_M
  for pass = 1, 3 do
    for i, n in ipairs(G.nodes) do
      local d0 = len(n[1], n[2])
      if (pass == 3 or n.main) and (pass > 1 or (d0 >= M.OPEN_M and inMap == false)) and G.comp[i] == G.big
        and d0 <= M.GATE_M then
        local d = len(n[1] - p[1], n[2] - p[2])
        if not bd or d < bd then best, bd = i, d end
      end
    end
    if best then break end
  end
  return best
end

-- the park's controls' road points: { inNode, outNode } (nil where none), with the nodes inside the park shut
local function endsOf(W, c, layout)
  local G = graphOf(W)
  local r = c.rect
  local shut = {}
  -- (a whole lot: its aisles and driveways, not a road along or across its outline, which the crews leave open)
  for i, n in ipairs(G.nodes) do
    if M.inParkOf(c, n[1], n[2]) and not (c.whole and not M.deepIn(c, n)) then shut[i] = true end
  end
  local ein, eout
  if layout.ends then
    ein, eout = layout.ends[1], layout.ends[2]
  else
    ein = { at(r, -r.hl - 5, 0) }
    eout = { at(r, r.hl + 5, 0) }
  end
  local function snap(p)
    local best, bd
    for i, n in ipairs(G.nodes) do
      if not shut[i] and #G.adj[i] > 0 then
        local d = len(n[1] - p[1], n[2] - p[2])
        if d <= M.END_SNAP_M and (not bd or d < bd) then best, bd = i, d end
      end
    end
    return best
  end
  return snap(ein), snap(eout), shut
end

-- how far by road: in from the gates and out to them ({ inLen, outLen }), nil when a gate cannot be reached
local function reachOf(W, c, layout, from, to, lenient)
  local G = graphOf(W)
  if layout.grid and not layout.ends then return nil end     -- (a grid with no way through)
  local ni, no, shut = endsOf(W, c, layout)
  if not ni or not no then return nil end
  -- (edges through the park: a road crossing it in one long edge, both ends outside)
  local cut = {}
  for u, es in ipairs(G.adj) do
    for _, e in ipairs(es) do
      local a, b = G.nodes[u], G.nodes[e[1]]
      if M.inParkOf(c, (a[1] + b[1]) / 2, (a[2] + b[2]) / 2) and not (c.whole and not (M.deepIn(c, a) or M.deepIn(c, b))) then
        cut[u] = cut[u] or {}
        cut[u][e[1]] = true
      end
    end
  end
  local total = 0
  local dIn, pIn = dijkstra(G, ni, shut, cut)
  local dOut, pOut = dIn, pIn
  if ni ~= no then dOut, pOut = dijkstra(G, no, shut, cut) end
  -- (the way by road as points: from the gate to the control, or from the control to the gate)
  local function path(prev, g, toward)
    local pts = {}
    local k = g
    while k do
      pts[#pts + 1] = { G.nodes[k][1], G.nodes[k][2] }
      k = prev[k]
    end
    if not toward then
      local r = {}
      for i = #pts, 1, -1 do r[#r + 1] = pts[i] end
      pts = r
    end
    return pts
  end
  local ways = {}
  local function far(dist)
    for v in pairs(dist) do
      local n = G.nodes[v]
      if len(n[1], n[2]) >= M.OPEN_M then return true end
    end
    return false
  end
  -- (lenient: a gate that cannot be reached is missed, MISS_COST, as long as the control still leads out of the map)
  local misses = 0
  local function side(gates, dist, prev, dir)
    local met = 0
    for _, g in ipairs(gates) do
      if dist[g] then
        met = met + 1
        total = total + dist[g]
        ways[#ways + 1] = { dir = dir, pts = path(prev, g, dir == 'in') }
      elseif lenient then
        misses = misses + 1
        total = total + M.MISS_COST
      else
        return false
      end
    end
    return met > 0 or far(dist)
  end
  if not side(from, dIn, pIn, 'in') then return nil end
  if not side(to, dOut, pOut, 'out') then return nil end
  return total, ways, misses
end
M._reachOf = reachOf

-- A stop's purpose from its place's type in the event file (locations[].type), or, where that says neither, from the
-- nearest of the event's places round it that does: near { { type, d (metres) } }. 'parc' or 'service'.
function M.purposeOf(placeType, near)
  if M.PARC_TYPES[placeType or ''] then return 'parc' end
  if M.SERVICE_TYPES[placeType or ''] then return 'service' end
  local best
  for _, n in ipairs(near or {}) do
    if (M.PARC_TYPES[n.type or ''] or M.SERVICE_TYPES[n.type or '']) and n.d <= M.RADIUS_M and (not best or n.d < best.d) then
      best = n
    end
  end
  return best and M.PARC_TYPES[best.type] and 'parc' or 'service'
end


-- The park for a stop whose point is (0, 0). Returns the chosen candidate ({ kind, score, rect, layout, ... }) or
-- nil, and every candidate tried (each with `why` it failed, or its score).
function M.generate(world, opts)
  opts = opts or {}
  local purpose = opts.purpose or 'service'
  local W = prepare(world)
  W.purpose = purpose
  W.cars = opts.cars or M.FIELD_DEFAULT
  local cands = {}
  if world.area and #world.area >= 3 then
    local R = M.minRect(world.area)
    if R then windowIn(W, R, 'area', cands) end
  end
  -- lots: by their outline where the map has one (and its stalls), else by their stalls alone
  local lots, used = {}, {}
  for _, poly in ipairs(world.lots or {}) do
    local R = M.minRect(poly)
    if R then
      local st = {}
      local x0, y0, x1, y1 = bboxOf(poly)
      for i, sl in ipairs(world.stalls or {}) do
        if not used[i] and sl.x >= x0 and sl.x <= x1 and sl.y >= y0 and sl.y <= y1 and inPoly(poly, sl.x, sl.y) then
          st[#st + 1] = sl
          used[i] = true
        end
      end
      lots[#lots + 1] = { R = R, poly = poly, stalls = st }
    end
  end
  local rest = {}
  for i, sl in ipairs(world.stalls or {}) do if not used[i] then rest[#rest + 1] = sl end end
  for _, l in ipairs(M.lotsFromStalls(rest)) do
    lots[#lots + 1] = { R = l.rect, poly = M.corners(l.rect), stalls = l.stalls }
  end
  for _, l in ipairs(lots) do
    if #l.stalls > 0 then
      wholeLot(W, l, purpose, cands)
    else
      windowIn(W, l.R, 'lot', cands, l.poly)
    end
  end
  if not opts.noYards then yards(W, cands) end
  if not opts.noStreets then streets(W, cands) end
  for _, c in ipairs(cands) do
    if not c.why then c.score = scoreOf(W, c) end
  end
  -- the best that has a way through: its layout, and the route from the road to your place and out again
  local passing = {}
  for _, c in ipairs(cands) do if not c.why then passing[#passing + 1] = c end end
  table.sort(passing, function(a, b) return a.score < b.score end)
  local best
  local function layoutOf(c)
    if c.kind == 'street' then
      return purpose == 'parc' and parcStreetLayout(c.rect, c.road.half or 3, W.cars, c.gaps, W)
        or streetLayout(c.rect, c.road.half or 3, purpose)
    elseif c.grid then
      return gridLayout(W, c, W.cars)
    elseif c.whole then
      return lotLayout(c, purpose, W.cars, W)
    end
    return yardLayout(c.rect, c.entry, c.exit, purpose, W.cars, c.flip)
  end
  -- (the other way round: a street turned end for end, a lot in by its way out; a yard's road side stays)
  -- (the ways it can be laid out: a street either way along, a yard mirrored, a whole lot in and out by any two of
  -- its first entrances far enough apart, or by one where no two serve; each a function that sets it up)
  local function variants(c)
    local out = {}
    if c.kind == 'street' then
      local r0, g0 = c.rect, c.gaps
      out[1] = function() c.rect, c.gaps, c.turned = r0, g0, false end
      out[2] = function()
        c.rect = rect(r0.cx, r0.cy, -r0.ux, -r0.uy, r0.hl, r0.hw)
        if g0 then
          local g = {}
          for i2, q in ipairs(g0) do g[i2] = { a = -q.a, s = -q.s } end    -- (turned end for end: sides swap too)
          c.gaps = g
        end
        c.turned = true
      end
    elseif c.whole then
      local ents = c.entrances or { c.entIn }
      local n = min(#ents, M.ENTRANCE_TRIES)
      local first = c.entIn
      local sep, one = {}, {}
      for a = 1, n do
        for b = 1, n do
          local ea, eb = ents[a], ents[b]
          local fn = function()
            c.entIn, c.entOut, c.combined = ea, eb, a == b
            c.turned = ea ~= first
          end
          if a == b then one[#one + 1] = fn
          elseif len(ea.x - eb.x, ea.y - eb.y) >= M.SEPARATE_M then sep[#sep + 1] = fn end
        end
      end
      out = sep
      out.single = one
    else
      local e0, x0_ = c.entry, c.exit
      out[1] = function() c.flip, c.entry, c.exit, c.turned = false, e0, x0_, false end
      out[2] = function() c.flip, c.entry, c.exit, c.turned = true, x0_, e0, true end
    end
    return out
  end
  local from, to = {}, {}
  local function gatesOf(pts, out)
    local seen = {}
    for _, p in ipairs(pts or {}) do
      local g = gateOf(W, p)
      if g and not seen[g] then seen[g] = true out[#out + 1] = g end
    end
  end
  gatesOf(opts.from, from)
  gatesOf(opts.to, to)
  -- (where no park can be reached from the stage before and left for the one after, as on a lone country road where
  -- the cars turn round, the controls need only lead out of the map)
  -- the candidates tried: the best ROUTE_TRIES, and the best of each kind besides (a yard beside a lone road where the
  -- streets fill the top places)
  local trials, inTrials, kinds = {}, {}, {}
  for n, c in ipairs(passing) do
    if n <= M.ROUTE_TRIES or not kinds[c.kind] then
      trials[#trials + 1], inTrials[c] = c, true
    end
    kinds[c.kind] = true
  end
  -- (a whole lot: the way through it found empty first, and the crews' places on it left empty, so a lane stays open;
  -- where the map has aisles the way keeps to them and their places stay)
  local function laneKept(c, l0)
    local rt0 = routeOf(W, c, { ends = l0.ends, stops = l0.stops, blocks = {} })
    if not rt0 then return end
    local bay = l0.stops.bay
    local keep = {}
    for _, sl in ipairs(c.slots0) do
      local near = false
      if not (abs(sl.x - bay.cx) < 0.5 and abs(sl.y - bay.cy) < 0.5) then
        -- (on the way: a car's half width and a little round the place, every metre along the way)
        local sr = slotRect(sl)
        local grown = rect(sr.cx, sr.cy, sr.ux, sr.uy, sr.hl + M.LANE_KEEP_M, sr.hw + M.LANE_KEEP_M)
        for q = 2, #rt0.pts do
          local a0, b0 = rt0.pts[q - 1], rt0.pts[q]
          local k = max(1, floor(len(b0[1] - a0[1], b0[2] - a0[2])))
          for t = 0, k do
            if inside(grown, a0[1] + (b0[1] - a0[1]) * t / k, a0[2] + (b0[2] - a0[2]) * t / k) then near = true break end
          end
          if near then break end
        end
      end
      if not near then keep[#keep + 1] = sl end
    end
    c.allSlots = keep
  end
  -- a street's way through: straight down its lane (or, for tents, in to your place on the verge and out again)
  local function streetRoute(l)
    local st = l.stops
    local a, b = st.inAt, st.outAt
    local dx, dy = b[1] - a[1], b[2] - a[2]
    local L = max(1e-6, len(dx, dy))
    dx, dy = dx / L, dy / L
    -- (along the lane to 8 m short of your place, in, out, and on 8 m past it: clear of the places either side)
    local t = (st.bay.cx - a[1]) * dx + (st.bay.cy - a[2]) * dy
    local function lanePt(u) u = max(0, min(L, u)) return { a[1] + dx * u, a[2] + dy * u } end
    local pts = { l.ends[1], a, lanePt(t - 8), { st.bay.cx, st.bay.cy }, lanePt(t + 8), b, l.ends[2] }
    local total = 0
    for q = 2, #pts do total = total + len(pts[q][1] - pts[q - 1][1], pts[q][2] - pts[q - 1][2]) end
    return { pts = pts, len = total, offroad = 0, onLot = 0, grass = 0 }
  end
  -- (the better of two results: more of the field, then fewer gates missed, then less grass, then two ways in over
  -- one, then (for one candidate's own ways) the shorter drive by road)
  local function better(a, b, sameOne)
    if not b then return true end
    -- (a service park: its gates and ground before its room, between two places; parc exposé: the whole field first)
    if purpose ~= 'parc' and not sameOne then
      if a.misses ~= b.misses then return a.misses < b.misses end
      if a.grass ~= b.grass then return a.grass < b.grass end
    end
    if a.short ~= b.short then return a.short < b.short end
    if a.misses ~= b.misses then return a.misses < b.misses end
    if a.grass ~= b.grass then return a.grass < b.grass end
    if a.single ~= b.single then return not a.single end
    return sameOne and a.d < b.d or false     -- (between two candidates, a tie keeps the better scored)
  end
  -- One candidate tried: each way it can be laid out that the cars can reach by road, in order (fewest gates missed,
  -- then two ways in, then the shortest drive), each with a way through scored, the best kept; it stops at one with
  -- nothing against it. Its result { fn (sets the way), layout, roads, misses, grass (over MAX_OFFROAD_M), short (cars
  -- of the field with no place), single, d } or nil.
  local function evaluate(c, from, to, lenient)
    local vs = variants(c)
    if c.whole then c.slots0 = c.slots0 or c.allSlots or c.slots end
    local order = {}
    local function ranked(list, single)
      for _, fn in ipairs(list) do
        fn()
        tick()
        if c.whole then c.allSlots = c.slots0 end
        local d, w, m = reachOf(W, c, layoutOf(c), from, to, lenient)
        if d then order[#order + 1] = { fn = fn, d = d, roads = w, misses = m, single = single } end
      end
    end
    ranked(vs, false)
    ranked(vs.single or {}, true)
    if #order == 0 then return nil, 'no road to its controls' end
    table.sort(order, function(a, b)
      if a.misses ~= b.misses then return a.misses < b.misses end
      if a.single ~= b.single then return not a.single end
      return a.d < b.d
    end)
    local bestR
    for _, r in ipairs(order) do
      r.fn()
      if c.whole then c.allSlots = c.slots0 end
      local l = layoutOf(c)
      if l.stops.bay then
        if c.whole and not c.grid then
          laneKept(c, l)
          l = layoutOf(c)
        end
        local rt
        if c.kind == 'street' then rt = streetRoute(l) else rt = l.stops.bay and routeOf(W, c, l) end
        if rt then
          l.lane, l.route = rt.pts, { len = rt.len, offroad = rt.offroad, onLot = rt.onLot }
          -- (over the grass: more than MAX_OFFROAD_M, but the organisers' own area is theirs to reach)
          local grass = (rt.grass > M.MAX_OFFROAD_M and c.kind ~= 'area') and rt.grass or 0
          -- (the field's cars on show, or its crews' tents)
          local placed = 0
          for _, it in ipairs(l.items) do
            if it.kind == (purpose == 'parc' and 'car' or 'tent') then placed = placed + 1 end
          end
          local short = max(0, W.cars - placed)
          local res = { fn = r.fn, layout = l, roads = r.roads, misses = r.misses, grass = grass, short = short,
            single = r.single, d = r.d, turned = c.turned, slots = c.allSlots }
          if better(res, bestR, true) then bestR = res end
          -- (nothing against it: as good as any later one can be)
          if short == 0 and grass == 0 and r.misses == order[1].misses and r.single == order[1].single then
            break
          end
        end
      end
    end
    if not bestR then return nil, 'no way through' end
    return bestR
  end
  -- Every gate met, on the paving, room for the whole field: the first such in score order. Else, of all, the best by
  -- the rule above.
  local results, order = {}, {}
  local function pass(from_, to_, lenient)
    for _, c in ipairs(trials) do
      local res, why = evaluate(c, from_, to_, lenient)
      tick()
      if res then
        if not results[c] then order[#order + 1] = c end
        if better(res, results[c], true) then results[c] = res end
        c.why, c.score = nil, c.score or c.score0
        -- (the organiser's own area: theirs, however many it holds; a service park: the best placed, its room for
        -- the field only part of its score)
        local enough = res.short == 0 or c.kind == 'area' or purpose ~= 'parc'
        if enough and res.grass == 0 and res.misses == 0 then
          results[c] = res
          return c
        end
      elseif not results[c] then
        c.why, c.score0, c.score = why, c.score, nil
      end
    end
  end
  best = pass(from, to, false)
  if not best and (#from > 0 or #to > 0) then best = pass(from, to, true) end
  if not best then
    for _, c in ipairs(order) do
      if better(results[c], best and results[best]) then best = c end
    end
  end
  if best then
    local res = results[best]
    res.fn()
    best.allSlots = res.slots
    best.layout, best.roads, best.misses, best.turned = res.layout, res.roads, res.misses, res.turned
    best.why, best.score = nil, best.score or best.score0
    if res.misses > 0 then best.gatesMissed = res.misses end
    if res.grass > 0 then best.grassy = res.grass end
  end
  -- (a lot's yellow before Service out: 15 m back along the way out from the boards, beside it)
  if best and best.layout.route then
    local pts, out = best.layout.lane, best.layout.stops.outAt
    local k, bd = nil, nil
    for q, p in ipairs(pts) do
      local d = len(p[1] - out[1], p[2] - out[2])
      if not bd or d < bd then k, bd = q, d end
    end
    -- (the point dist back along the way from the boards, and the way's heading there)
    local function back(dist)
      local q, left, x, y, tx, ty = k, dist, pts[k][1], pts[k][2], nil, nil
      while q > 1 do
        local ax, ay = pts[q - 1][1], pts[q - 1][2]
        local l = len(x - ax, y - ay)
        if l > 1e-6 then
          tx, ty = (x - ax) / l, (y - ay) / l
          if l >= left then return x - tx * left, y - ty * left, tx, ty end
          left = left - l
        end
        x, y, q = ax, ay, q - 1
      end
      return x, y, tx, ty
    end
    -- (a grid's: beside the way where nothing else is, a crew's pitch, another way, a tree or a building, as near
    -- WARN_OUT_M back as it finds such a place)
    local function clear(x, y, loose)
      local L = best.layout
      -- (well before the boards as the driver sees it, and inside the park)
      if len(x - out[1], y - out[2]) < M.WARN_OUT_MIN_M then return false end
      if best.poly and not inPoly(best.poly, x, y) then return false end
      if not best.poly and best.rect and not inside(best.rect, x, y, 0.5) then return false end
      for _, rd in ipairs(loose and {} or gridNear(W.roadGrid, rect(x, y, 1, 0, 0.6, 0.6), 8)) do
        local road = rd.road or {}
        if not M.LOT_ROADS[road.subclass or ''] and segDist(x, y, rd[1], rd[2], rd[3], rd[4]) <= (road.half or 3) + 1 then
          return false
        end
      end
      for _, b in ipairs(L.blocks or {}) do if inside(b, x, y, -0.6) then return false end end
      for _, wy in ipairs(L.ways or {}) do
        if segDist(x, y, wy[1], wy[2], wy[3], wy[4]) <= (wy.half or 3) + (loose and 0.3 or 0.9) then return false end
      end
      local r = rect(x, y, 1, 0, 0.6, 0.6)
      for _, t in ipairs(gridNear(W.tGrid, r, 2)) do if len(t[1] - x, t[2] - y) < 1.5 then return false end end
      for _, poly in ipairs(gridNear(W.bGrid, r, 0)) do if polyHits(r, poly, 0.3) then return false end end
      return true
    end
    for _, it in ipairs(best.layout.items) do
      if it.kind == 'tcWarnOut' and k and k > 1 then
        if best.layout.grid then
          local done = false
          -- (never back past your bay: the warning is for leaving)
          local bay, toBay = best.layout.stops.bay, math.huge
          for dd = 0, 120 do
            local bx_, by_ = back(dd)
            if bay and len(bx_ - bay.cx, by_ - bay.cy) < 3 then toBay = dd break end
          end
          -- (strictly first, then with less room to the ways; nowhere at all: no warning, rather than one at the boards)
          for _, loose in ipairs({ false, true }) do
            for step = 0, 2 * M.WARN_OUT_M do
              local dist = M.WARN_OUT_M + ((step % 2 == 0) and step / 2 or -(step + 1) / 2)
              if not done and dist >= 6 and dist <= toBay - 4 then
                local x, y, tx, ty = back(dist)
                if tx then
                  for _, sg in ipairs({ 1, -1 }) do
                    local off = M.GRID_LANE_W / 2 + 1
                    if not done and clear(x + ty * off * sg, y - tx * off * sg, loose) then
                      it.x, it.y, it.dx, it.dy = x + ty * off * sg, y - tx * off * sg, tx, ty
                      done = true
                    end
                  end
                end
              end
            end
          end
          if not done then it.drop = true end
        else
          local x, y, tx, ty = back(M.WARN_OUT_M)
          if tx then it.x, it.y, it.dx, it.dy = x + ty * 2.5, y - tx * 2.5, tx, ty end
        end
      end
    end
  end
  if best and best.layout then
    local kept = {}
    for _, it in ipairs(best.layout.items) do if not it.drop then kept[#kept + 1] = it end end
    best.layout.items = kept
  end
  -- (only the one chosen keeps a layout)
  for _, c in ipairs(cands) do if c ~= best then c.layout = nil end end
  -- (the list kept for a look: passing ones by score, then the failed, trimmed)
  table.sort(cands, function(a, b)
    if (a.why == nil) ~= (b.why == nil) then return a.why == nil end
    if a.score and b.score then return a.score < b.score end
    return len(a.rect.cx, a.rect.cy) < len(b.rect.cx, b.rect.cy)
  end)
  while #cands > M.MAX_CANDIDATES do cands[#cands] = nil end
  if not best then return nil, cands end
  best.purpose = purpose
  -- the warning before the way in: WARN_M back along the road the cars come in by, on its right-hand verge
  local inWay
  for _, w in ipairs(best.roads or {}) do if w.dir == 'in' and #w.pts >= 2 then inWay = w.pts break end end
  if inWay then
    local left, k = M.WARN_M, #inWay
    local x, y, tx, ty = inWay[k][1], inWay[k][2], nil, nil
    while k > 1 do
      local ax, ay = inWay[k - 1][1], inWay[k - 1][2]
      local l = len(x - ax, y - ay)
      if l > 1e-6 then
        tx, ty = (x - ax) / l, (y - ay) / l            -- (the way the cars drive)
        if l >= left then x, y = x - tx * left, y - ty * left left = 0 break end
        left = left - l
      end
      x, y = ax, ay
      k = k - 1
    end
    if tx then
      local _, _, _, rd = nearestRoad(W, x, y, 20, false)
      local off = (rd and rd.half or 3) + 1
      for _, it in ipairs(best.layout.items) do
        if it.kind == 'tcWarnIn' then it.x, it.y, it.dx, it.dy = x + ty * off, y - tx * off, tx, ty end
      end
    end
  elseif best.kind ~= 'street' then
    -- (no stage either side known: on the verge of the road it is put by; a straight 25 m off a bend is in a field)
    for _, it in ipairs(best.layout.items) do
      if it.kind == 'tcWarnIn' then
        local d, x, y, rd, tx, ty = nearestRoad(W, it.x, it.y, 40, false)
        if best.layout.grid and d <= 40 and tx then
          -- (a grid's is at its turn in: WARN_M back along the road, away from the way out)
          local o = best.layout.ends and best.layout.ends[2] or { best.rect.cx, best.rect.cy }
          local sg = ((o[1] - x) * tx + (o[2] - y) * ty > 0) and -1 or 1
          d, x, y, rd, tx, ty = nearestRoad(W, x + sg * tx * M.WARN_M, y + sg * ty * M.WARN_M, 40, false)
        end
        if d <= 40 and tx then
          local nx, ny = -ty, tx
          if (best.rect.cx - x) * nx + (best.rect.cy - y) * ny < 0 then nx, ny = -nx, -ny end
          local off = (rd.half or 3) + 1
          it.x, it.y = x + nx * off, y + ny * off
        end
      end
    end
  end
  return best, cands
end

return M
