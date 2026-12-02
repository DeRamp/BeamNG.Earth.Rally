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
M.BAY_W, M.BAY_D = 3.5, 6   -- the box the car stops in under its tent (nose in)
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
M.MAX_CANDIDATES = 600      -- kept for a look at what was tried (the best and every kind's best first)

------------------------------------------------------------------------------------------ geometry

local sqrt, abs, min, max, floor = math.sqrt, math.abs, math.min, math.max, math.floor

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
      if rr then out[#out + 1] = { rect = rr, n = #ss } end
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
      if rd ~= opts.ignoreRoad and not (opts.lot and (M.LOT_ROADS[rd.subclass or ''] or M.LOT_THROUGH[rd.class or '']))
        and segHits(box, p[1], p[2], p[3], p[4], 1.0) then
        return 'a road crosses it', 0, 0
      end
    end
  end
  local trees = 0
  for _, t in ipairs(gridNear(W.tGrid, box, 0)) do
    if inside(box, t[1], t[2]) then trees = trees + 1 end
  end
  if trees > (M.MAX_TREES[kind] or 4) then return string.format('%d trees', trees), trees, 0 end
  local ground = W.raw.ground
  local slope = 0
  if ground then
    -- the plane through the samples (a symmetric grid: each gradient on its own), and the worst point off it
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
      if slope > M.MAX_SLOPE then return string.format('not flat (%.0f %% slope)', slope * 100), trees, slope end
      if bump > M.MAX_BUMP_M then return string.format('not flat (%.1f m bump)', bump), trees, slope end
    end
  end
  return nil, trees, slope
end
M._check = function(world, r, kind, opts) return check(prepare(world), r, kind, opts) end

local function scoreOf(W, c)
  local s = (M.KIND_COST[c.kind] or 100) + len(c.rect.cx, c.rect.cy) + c.trees * M.TREE_COST + (c.slope or 0) * 100 * M.SLOPE_COST
  if c.small then s = s + M.SMALL_COST end
  if c.kind == 'yard' then
    for _, p in ipairs(W.raw.parks or {}) do
      local x, y = p[1] or p.x, p[2] or p.y
      if len(c.rect.cx - x, c.rect.cy - y) <= M.PARK_NEAR_M then s = s - M.PARK_BONUS_M c.nearPark = true break end
    end
  end
  return s
end

------------------------------------------------------------------------------------------ the layouts

-- Everything a yard / lot / area park puts down, in its rectangle (road side at b = -hw, so +v leads in):
--   items { { kind, x, y, dx, dy, own } }: tcWarnIn, tcIn (2), tent (own: yours), bay, tcWarnOut, tcOut (2)
--   lane { {x, y} ... } the one-way route, from the road at the entrance to the road at the exit
--   stops: inAt (between the Service in boards), bay (your box: a rect), outAt (between the Service out boards)
local function yardLayout(r, entryRoad, exitRoad)
  local hl, hw = r.hl, r.hw
  local items = {}
  local function put(kind, a, b, da, db, extra)
    local x, y = at(r, a, b)
    local dx, dy = r.ux * da - r.uy * db, r.uy * da + r.ux * db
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
  local a0, a1 = aIn + 6, aOut - 6
  local n = floor((a1 - a0) / M.SLOT_M) + 1
  local span = (n - 1) * M.SLOT_M
  local first = (a0 + a1) / 2 - span / 2
  local mine = floor((n + 1) / 2)
  local stops = {}
  for i = 1, n do
    local a = first + (i - 1) * M.SLOT_M
    local own = i == mine
    put('tent', a, hw - M.BACK_M - M.TENT_D / 2, 0, -1, { own = own })
    if own then
      local bx, by = at(r, a, bayFront + M.BAY_D / 2)
      stops.bay = rect(bx, by, -r.uy, r.ux, M.BAY_D / 2, M.BAY_W / 2)      -- (its long side the way in)
      put('bay', a, bayFront + M.BAY_D / 2, 0, 1)
    end
  end
  local nearBack = -hw + M.BACK_M
  if (bLane - M.LANE_CLEAR_M) - (nearBack + M.BAY_D) >= 0 then
    for i = 1, n do
      local a = first + (i - 1) * M.SLOT_M
      -- (clear of the in / out boards' corners)
      if a - M.TENT_W / 2 > aIn + 5 and a + M.TENT_W / 2 < aOut - 5 then
        put('tent', a, nearBack + M.TENT_D / 2, 0, 1, { own = false, near = true })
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
  items[#items + 1] = { kind = 'tcWarnIn', x = wx, y = wy, dx = r.ux, dy = r.uy }
  stops.inAt = { at(r, aIn, -hw + 4) }
  stops.outAt = { at(r, aOut, -hw + 4) }
  return { items = items, lane = lane, stops = stops, slots = n }
end
M._yardLayout = yardLayout

-- A street park: r centred on the road, u the driving way, the tents on the right (b < 0). half: the road's half
-- width there.
local function streetLayout(r, half)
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
    put('tent', a, tb, 1, 0, { own = own, street = true })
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
  return { items = items, lane = lane, stops = stops, slots = n }
end

------------------------------------------------------------------------------------------ the candidates

local function add(cands, c) cands[#cands + 1] = c end

-- a lot or an area's rectangle: the park's window inside it, at the preferred size or else the smallest, slid over
-- the lot every WINDOW_STEP_M both ways and turned either way round (its road side the long side nearer a road);
-- the one passing every check nearest the point is kept (or, when none passes, the nearest that failed, to show why)
M.WINDOW_STEP_M = 4
local function windowIn(W, R, kind, cands, poly)
  if 2 * R.hl < M.L_MIN or 2 * R.hw < M.W_MIN then
    add(cands, { kind = kind, lot = R, rect = R, why = string.format('too small (%.0f x %.0f m)', 2 * R.hl, 2 * R.hw),
      trees = 0, slope = 0 })
    return
  end
  local best, failed
  for _, size in ipairs({ { M.L_PREF, M.W_PREF, false }, { M.L_MIN, M.W_MIN, true } }) do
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
            c.why, c.trees, c.slope = check(W, r, kind, { lot = true })
            -- (last: the slowest check)
            if not c.why and kind == 'lot' and pavedShare(W, r, poly) < M.PAVED_SHARE then c.why = 'off the lot' end
          end
          c.dist = len(cx, cy) + d * 0.25
          if not c.why then
            if not best or c.dist + c.trees * M.TREE_COST < best.dist + best.trees * M.TREE_COST then best = c end
          elseif not failed or c.dist < failed.dist then
            failed = c
          end
        end
      end
    end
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
  for _, rd in ipairs(W.roads) do
    local cls = rd.class or ''
    if not M.BIG_ROADS[cls] and not M.LOT_ROADS[rd.subclass or ''] and (rd.subclass or '') ~= 'driveway' then
      local pts = rd.pts
      local carry = 0
      for i = 1, #pts - 1 do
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
                for _, size in ipairs({ { M.L_PREF, M.W_PREF, false }, { M.L_MIN, M.W_MIN, true } }) do
                  local off = (rd.half or 3) + M.ROAD_GAP_M + size[2] / 2
                  local r = rect(px + nx * off, py + ny * off, ux, uy, size[1] / 2, size[2] / 2)
                  local c = { kind = 'yard', rect = r, small = size[3], road = rd }
                  local why, trees, slope = check(W, r, 'yard', {})
                  c.why, c.trees, c.slope = why, trees, slope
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
local function streets(W, cands)
  for _, rd in ipairs(W.roads) do
    local cls = rd.class or ''
    if not M.BIG_ROADS[cls] and not M.LOT_ROADS[rd.subclass or ''] and (rd.subclass or '') ~= 'driveway' then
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
          local dev = 0
          for k = 0, 10 do
            local px, py = pointAt(s - hl + k * M.STREET_L / 10)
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
              local bx, by = at(r, 0, -(half + 1 + M.TENT_D / 2))
              local strip = rect(bx, by, r.ux, r.uy, hl - 20, M.TENT_D / 2 + 0.5)
              c.why, c.trees, c.slope = check(W, r, 'street', { box = strip, ignoreRoad = rd })
              if not c.why then
                -- no other road may cross the strip (a junction in the middle of the tents)
                for _, p in ipairs(gridNear(W.roadGrid, strip, 0)) do
                  if p.road ~= rd and segHits(strip, p[1], p[2], p[3], p[4], 0) then
                    c.why = 'a junction in it'
                    break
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

------------------------------------------------------------------------------------------ the park

-- The park for a stop whose point is (0, 0). Returns the chosen candidate ({ kind, score, rect, layout, ... }) or
-- nil, and every candidate tried (each with `why` it failed, or its score).
function M.generate(world, opts)
  opts = opts or {}
  local W = prepare(world)
  local cands = {}
  if world.area and #world.area >= 3 then
    local R = M.minRect(world.area)
    if R then windowIn(W, R, 'area', cands) end
  end
  local lots = {}
  for _, l in ipairs(M.lotsFromStalls(world.stalls)) do lots[#lots + 1] = { R = l.rect } end
  for _, poly in ipairs(world.lots or {}) do
    local R = M.minRect(poly)
    if R then lots[#lots + 1] = { R = R, poly = poly } end
  end
  for _, l in ipairs(lots) do
    if len(l.R.cx, l.R.cy) <= M.RADIUS_M + l.R.hl then windowIn(W, l.R, 'lot', cands, l.poly) end
  end
  if not opts.noYards then yards(W, cands) end
  streets(W, cands)
  local best
  for _, c in ipairs(cands) do
    if not c.why then
      c.score = scoreOf(W, c)
      if not best or c.score < best.score then best = c end
    end
  end
  -- (the list kept for a look: passing ones by score, then the failed, trimmed)
  table.sort(cands, function(a, b)
    if (a.why == nil) ~= (b.why == nil) then return a.why == nil end
    if a.score and b.score then return a.score < b.score end
    return len(a.rect.cx, a.rect.cy) < len(b.rect.cx, b.rect.cy)
  end)
  while #cands > M.MAX_CANDIDATES do cands[#cands] = nil end
  if not best then return nil, cands end
  if best.kind == 'street' then
    best.layout = streetLayout(best.rect, best.road.half or 3)
  else
    best.layout = yardLayout(best.rect, best.entry, best.exit)
    -- the warning before Service in: on the verge of the road it is put by (a straight 25 m off a bend is in a field)
    for _, it in ipairs(best.layout.items) do
      if it.kind == 'tcWarnIn' then
        local d, x, y, rd, tx, ty = nearestRoad(W, it.x, it.y, 40, false)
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
