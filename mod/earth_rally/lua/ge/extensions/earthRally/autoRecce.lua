-- earthRally/autoRecce: the auto recce -- a stage's map line matched onto BeamNG.Earth's own roads here in the
-- running game, so a map dropped into the import folder drives with no recce and no Python.
--
-- The line a stage is timed on has until now come from one of two places: a recce the player drove, or
-- tools/auto_recce.py, a developer tool needing BeamNG.Earth's source and its Python environment. This is the same
-- matching, in the mod's own Lua: ask BeamNG.Earth for a window of its AI road graph at each point along the stage
-- corridor (earthAdapter.roadGraph), stitch the windows by node name, route along the roads from point to point of
-- the organisers' line, and write the same file tools/auto_recce.py writes -- earthRally/matched/<event>__<stage>.json,
-- which events.stageLine already prefers when there is no recce.
--
-- What is ported from tools/auto_recce.py and what is not
--
--   Ported, at the same constants, so the two produce comparable lines: resample, the waypoint snap, the A* between
--   consecutive snaps, the detour test, the gap stretches kept on the organisers' line and eased in and out over
--   BLEND_M, the junction landmarks (branch / angle), and the output file's every key -- and one key more, `narrows`
--   (M.narrows), which the Python cannot write: it has no road widths.
--
--   Not ported, and not needed: the Python's whole road-graph build. It read the map cells itself, merged vertices
--   within MERGE_M, cut roads into PIECE_M pieces and bridged dead ends within BRIDGE_M / BRIDGE_ON_LINE_M, all to
--   recover a connected graph from per-cell road geometry. The road graph arrives already simplified, with junction
--   connectors shared and one node per junction, so MERGE_M, PIECE_M, BRIDGE_M, BRIDGE_ON_LINE_M, ON_LINE_M and the
--   NOT_ROADS filter (the graph is the AI's: it holds drivable roads only) all have nothing left to do here.
--
--   Not available, and no substitute invented: the bridges. See M.BRIDGES_NOT_AVAILABLE below.
--
-- Heights come from the graph's own z, which is the drivable surface with bridge decks and tunnel floors already
-- baked in -- better than the Python's DEM sample, which reads the bare ground and so sits under a bridge deck.
-- Across a gap stretch, where there is no road to take a height from, the height is interpolated between the road
-- at each end of the gap; the Python sampled the DEM there. That is the one place this produces a worse height than
-- the tool, and it is in a stretch already flagged so the co-driver calls no notes.
--
-- Everything from the frame maths down is pure and offline (tests/test_autorecce.lua): the accumulation takes
-- lat / lon, never game coordinates, because BeamNG.Earth rebases the world origin and every game coordinate kept
-- across a rebase is stale.
-- (not geo.lua: its resample, cumulative and locate all work on a line the car is driving along and keep the
-- game's own frame. What is needed here is the Python tool's own frame and resample, point for point, or a line
-- matched in the game and one matched by the tool would not agree. geo.metres uses the same approximation as
-- M.frame below, and the two can be checked against each other -- tests/test_autorecce.lua does.)
local earth = require('earthRally/earthAdapter')
local events = require('earthRally/events')
local junctions = require('earthRally/junctions')
local geo = require('earthRally/geo')
local lineStats = require('earthRally/lineStats')

local M = {}

-- The auto recce's own version, written into every matched line it makes (`recceVersion`). A matched line with an
-- older one, or none (every line made before this was kept, and tools/auto_recce.py's), is stale: events.stageLine
-- does not run on it, so the stage is recced again live as it is driven (liveRecce.lua) and the new line replaces it.
-- **Bump it with every change that can alter a matched line** -- the matching, its constants, junctions.lua's rules,
-- the live recce's stitching. tests/test_recce_version.lua holds a fingerprint of that code and fails until it is
-- bumped (or, for a change that cannot alter a line, the fingerprint is recorded again on purpose).
M.VERSION = 2    -- 2: the junction a stage starts off is taped (F52, the bug sweep)

local floor, sqrt, abs, huge = math.floor, math.sqrt, math.abs, math.huge
local R_EARTH = 6371008.8

------------------------------------------------------------------------------------------ constants

-- (tools/auto_recce.py's own, at the same values: a line matched here and one matched there should agree -- except
--  where the organisers' line is rough: the bridge over missed waypoints (SPARSE_M) is the mod's only)
M.WAYPOINT_M = 400.0        -- the organisers' line is followed through a point every this many metres
M.SNAP_M = 60.0             -- a waypoint this close to a road is on it (else that stretch has no road on the map)
M.SPARSE_M = 300.0          -- the organisers' line this long between two of its points is rough there: a run of
                            -- waypoints that miss the road is bridged along the roads (M.match)
M.NEAR_M = 15.0             -- a road this far from the organisers' line costs double per metre (quadratic beyond)
M.CORRIDOR_M = 300.0        -- roads further than this from the line are not used
M.DETOUR_MAX = 1.4          -- a route between two waypoints longer than this times their distance along the line
                            -- + 100 m is a detour: that stretch is kept as the organisers' line
M.BLEND_M = 120.0           -- a stretch on the organisers' line eased into the road over this at each end
M.OUT_STEP_M = 4.0          -- the matched line's point spacing (as a recce's)
M.HEIGHT_OFFSET_M = 0.2     -- a recce's heights (the car's position) sit this far above the surface
-- (the junction rule's own live in junctions.lua, shared with the live road map's finder: these are the same
--  numbers, named here as they always were)
M.JUNCTION_LOOK_M = junctions.JUNCTION_LOOK_M     -- a junction's roads: their way this far from it
M.SIDE_ROAD_MIN_M = junctions.SIDE_ROAD_MIN_M     -- a side road shorter than this (a driveway, a stub) is no junction
M.TURN_DEG = junctions.TURN_DEG                   -- the stage turning more than this at a junction: a turn there
M.FORK_DEG = junctions.FORK_DEG                   -- a side road within this of the stage's way on: a fork
M.JUNCTION_GAP_M = junctions.JUNCTION_GAP_M       -- junctions closer than this along the stage: one
M.ON_LINE_M = junctions.ON_LINE_M                 -- a junction node this close to the matched line is on it

-- the windows
M.RADIUS_M = 1000.0         -- each window is a square of this half size round the point we name
M.MAX_RADIUS_M = 2000.0     -- BeamNG.Earth's own cap on it (assumed: see the note on the API at the foot of this file)
M.COVER_SAMPLE_M = 20.0     -- the stage corridor is checked for coverage at a point every this far along it
M.RETRIES = 2               -- a window re-asked for this many times when the world's origin moved under it
-- (1.7.3) a window that timed out or came back with an error asked again this many times, on a count of its own:
-- BeamNG.Earth builds windows on one thread behind the world's own load, and in the 1.7.1 logs a cold window took
-- up to 21 s. One that never answers is BeamNG.Earth not answering, not ground with no map data.
M.ERROR_RETRIES = 2
-- (1.7.3) ... each after a wait. After 'timed out', TIMEOUT_RETRY_DELAY_S: BeamNG.Earth's server goes on building the
-- window that timed out on its one thread, so asking again a moment later only queues behind that same build.
-- After any other error worth asking again, RETRY_DELAY_S.
M.RETRY_DELAY_S = 2
M.TIMEOUT_RETRY_DELAY_S = 15

-- (1.7.3) BeamNG.Earth's road-graph errors that asking again cannot change (the fork's server/earthd.py road_graph
-- handler): its own reason for the player, or nil for one worth asking again -- a timeout, an exception's name (any
-- bare class name, one CamelCase word: IncompleteRead, BrokenProcessPool), an answer that could not be read. An
-- error not known here is not asked again either: it is said as it came.
local WINDOW_ERRORS = {
  { "roads are off",
    "BeamNG.Earth's roads are off, so it has no road graph: turn its roads on, then run the auto recce again" },
  { "without roads", "BeamNG.Earth was started without roads, so it has no road graph: start it with its roads on" },
  { "no world yet", "BeamNG.Earth has no world loaded yet: wait until it is, then run the auto recce again" },
  { "bad coordinates", "BeamNG.Earth could not read a point of this stage (bad coordinates)" },
  -- (the fork's dem / gradesep exception for data not in the cache: asking again cannot fetch it)
  { "NotOnDisk", "part of this stage has no map data on this computer (NotOnDisk)" },
}
function M.windowErrorWhy(what)
  what = tostring(what or '')
  for _, e in ipairs(WINDOW_ERRORS) do
    if what:find(e[1], 1, true) then return e[2] end
  end
  if what == 'timed out' or what == 'no answer' or what == 'no roads in the answer'
     or what:find('could not be read', 1, true) or what:find('world moved on', 1, true)
     or what:find('set down', 1, true)     -- (the walk's car landed off the window: teleported again)
     or what:match('^[%a_][%w_%.]*Error$') or what:match('^[%a_][%w_%.]*Exception$')
     or what:match('^[%a_][%w_%.]*Timeout$') or what:match('^%u[%l%d]+%u%w*$') then
    return nil
  end
  return 'BeamNG.Earth could not give the roads for this part of the stage (' .. what .. ')'
end

-- There is no bridge flag in the road graph. Nodes on a bridge carry the deck height, which is the right height,
-- but nothing in the nodes or the edges says "this stretch is a bridge", and it cannot be recovered from the
-- heights (a road in a cutting looks the same). So `bridges` is written empty -- NOT because the stage has no
-- bridges, but because this recce cannot see them. The 'overBridge' landmark (stageWriter.LANDMARKS, read through
-- events.landmarks) is therefore never called on a stage matched in the game, and is called on the same stage
-- matched by tools/auto_recce.py, which reads BeamNG.Earth's level ranges and does know. Nobody should read an
-- empty list here as a statement about the road.
M.BRIDGES_NOT_AVAILABLE = 'the in-game road graph has no bridge flag'

-- The road's heights between the graph's nodes (the pacenote rebuild, 2026-11-20, step 4). The graph has a height
-- at its nodes only, and they sit 30 - 120 m apart on a straight, so a crest between two of them is not on the line
-- at all. So while a window is loaded round the car, the ground under each of its roads near the stage is read with
-- rays down every RAY_STEP_M (from RAY_ABOVE_M over the graph's height: high enough for a crest well above the
-- straight line between two nodes, and again lower, under a branch). Which ground is the road's is told by the
-- road itself, not by the graph's straight line (M.pickRays): walked from each node, a ground climbing more than
-- RAY_GRADE from the last one kept is not the road's -- the valley under a bridge with no collision, a treetop --
-- and a ground kept both ways is the road's. The matched line then takes graph + the rays' offset from it,
-- smoothed over RAY_BLEND_N points either side, with no offset where no ray was kept (M.rayHeights): where the
-- rays stop, the line eases back to the graph's height instead of stepping to it. Nothing loaded to hit (the fork's
-- cached windows): the graph's heights, as before.
M.RAY_HEIGHTS = true
M.RAY_STEP_M = 4.0
M.RAY_SNAP_M = 3.0
M.RAY_ABOVE_M = { 15, 6, 2 }  -- m above the graph's height the rays start
M.RAY_DOWN_M = 45
M.RAY_GRADE = 0.3             -- a road climbs at most this between two grounds kept (per metre along)
M.RAY_GAP_MAX = 3             -- ... counted over this many points at most since the last kept (a long bridge with no
                              -- collision, or canopy: the valley floor or the treetops never come within reach)
M.RAY_BUDGET = 400            -- rays cast a frame at most: the rest of a window's next frame (M.update), the car
                              -- still there
M.RAY_AGREE_M = 0.5           -- the walks from either end keep the same ground, to this
M.RAY_NEAR_M = 80.0           -- only roads this near the organisers' line (the stage's own, within SNAP_M or so)
M.RAY_BLEND_N = 4             -- the offset smoothed over this many points either side (sigma half of it)
M.RAY_MAX_OFF_M = 15          -- an offset larger than this from the graph is not believed

M.SOURCE = "BeamNG.Earth's roads (the in-game auto recce)"

-- How an auto recce ended, which the menu needs apart from the sentence because the four endings are four
-- colours (docs/mockups-1.3.0/auto-recce-button.html section 5, main.lua's autoDone). The sentence alone will not
-- do: the page would have to match on its wording, and the wording is the part that changes.
--   DONE     the file is written; the stage's own status says the rest
--   PARTIAL  part of the stage has no map data on this computer: nothing written, and running it again after
--            driving that ground is what helps
--   NODATA   there was nothing to match to anywhere on the stage: nothing written. A normal outcome for ground
--            the player has never been over -- not an error, and not shown as one
--   FAILED   it stopped part way: nothing written
M.DONE, M.PARTIAL, M.NODATA, M.FAILED = 'done', 'partial', 'nodata', 'failed'

-- Overridable for the tests: wall seconds (`seconds` in the file is how long the whole auto recce took, most of it
-- spent waiting on BeamNG.Earth between windows, so this is wall time and not os.clock's CPU time).
function M.clock() return os.time() end
-- (1.7.3, item 7) The legs' timing for main.lua's one log line: the game's high-resolution wall clock where there is
-- one (os.clockhp, as runner.lua and props.lua use), else os.clock. Overridable for the tests.
M.wall = rawget(os, 'clockhp') or os.clock

------------------------------------------------------------------------------------------ pure geometry

local function round(v, n) local m = 10 ^ n return floor(v * m + 0.5) / m end

local function dist(a, b)
  local dx, dy = b.x - a.x, b.y - a.y
  return sqrt(dx * dx + dy * dy)
end

-- A flat frame in metres east / north of (lat0, lon0) -- the same equirectangular approximation as geo.metres and
-- as the Python tool's Frame. The stage's own frame, not the game's: it does not move when the world's origin does.
function M.frame(lat0, lon0)
  local ky = math.rad(1) * R_EARTH
  local kx = ky * math.cos(math.rad(lat0))
  return {
    xy = function(lat, lon) return { x = (lon - lon0) * kx, y = (lat - lat0) * ky } end,
    latlon = function(x, y) return lat0 + y / ky, lon0 + x / kx end,
  }
end

-- The polyline every `step` m along it (the first and the last point kept), and the distance along it of each.
-- z is carried through where both ends of a segment have one.
--
-- (Not geo.resample: that one replaces the last sample when the line's end is within a quarter step of it, and the
-- output file's `ll(s)` reads a point back by index as round(s / OUT_STEP_M), which wants the spacing exactly even
-- all the way and the end simply added. This is the Python tool's resample, which is also what produced the 116
-- matched files on this machine.)
function M.resample(pts, step)
  local n = #pts
  if n == 0 then return {}, {} end
  local out = { { x = pts[1].x, y = pts[1].y, z = pts[1].z, w = pts[1].w } }
  local along = { 0 }
  local acc, carry = 0.0, 0.0
  for i = 1, n - 1 do
    local a, b = pts[i], pts[i + 1]
    local seg = dist(a, b)
    local pos = step - carry
    while pos <= seg do
      local t = pos / seg
      out[#out + 1] = { x = a.x + (b.x - a.x) * t, y = a.y + (b.y - a.y) * t,
                        z = (a.z and b.z) and (a.z + (b.z - a.z) * t) or nil,
                        w = (a.w and b.w) and (a.w + (b.w - a.w) * t) or nil }
      along[#along + 1] = acc + pos
      pos = pos + step
    end
    carry = seg - (pos - step)
    acc = acc + seg
  end
  -- (the line's own end always: dropping it when near the last point cut matched lines up to a quarter step short
  -- of the flying finish -- tools/auto_recce.py's own note, review 2026-11-12)
  if dist(out[#out], pts[n]) > 0.5 then
    out[#out + 1] = { x = pts[n].x, y = pts[n].y, z = pts[n].z, w = pts[n].w }
    along[#along + 1] = acc
  end
  return out, along
end

-- The signed angle from u to v (degrees, + to the left). tools/auto_recce.py's _angle.
M.angle = junctions.angle

-- Distance from p to the segment a -> b.
local function segDist(p, a, b)
  local dx, dy = b.x - a.x, b.y - a.y
  local l2 = dx * dx + dy * dy
  local t = 0
  if l2 > 1e-12 then
    t = ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2
    if t < 0 then t = 0 elseif t > 1 then t = 1 end
  end
  local ex, ey = a.x + dx * t - p.x, a.y + dy * t - p.y
  return sqrt(ex * ex + ey * ey)
end
M.segDist = segDist

-- Distance from p to a polyline (the Python's seg_dist for one point).
local function polyDist(p, pts)
  local best = huge
  for i = 1, #pts - 1 do
    local d = segDist(p, pts[i], pts[i + 1])
    if d < best then best = d end
  end
  return best
end
M.polyDist = polyDist

-- A grid of a polyline's segments, so "is this node on the matched line?" is not every node against every segment
-- (a 12 km stage: ~3,000 segments against a few thousand junction candidates, which the Python did in numpy and
-- Lua should not do at all). cell: the bucket size in metres.
-- (1.7.3) The key is a number, not a string: the build asks this for every node of every window, and a string
-- made per cell looked at was the garbage the grid was meant to save. Exact for any cell index within +-2^20, which
-- at the cell sizes used here is thousands of kilometres.
local NO_SEGS = {}
local function segGrid(pts, cell)
  local b = {}
  local function key(cx, cy) return (cx + 1048576) * 2097152 + (cy + 1048576) end
  for i = 1, #pts - 1 do
    local a, c = pts[i], pts[i + 1]
    local x0, x1 = floor(math.min(a.x, c.x) / cell), floor(math.max(a.x, c.x) / cell)
    local y0, y1 = floor(math.min(a.y, c.y) / cell), floor(math.max(a.y, c.y) / cell)
    for cx = x0, x1 do
      for cy = y0, y1 do
        local k = key(cx, cy)
        local t = b[k]
        if not t then t = {} b[k] = t end
        t[#t + 1] = i
      end
    end
  end
  -- The nearest point of the line to p within `reach`: the distance and the index of the nearer end of the nearest
  -- segment, or nil when nothing is in reach.
  return function(p, reach)
    local rings = floor(reach / cell) + 1
    local cx, cy = floor(p.x / cell), floor(p.y / cell)
    local bd, bi = huge, nil
    for ix = cx - rings, cx + rings do
      for iy = cy - rings, cy + rings do
        for _, i in ipairs(b[key(ix, iy)] or NO_SEGS) do
          local d = segDist(p, pts[i], pts[i + 1])
          if d < bd then
            bd = d
            bi = (dist(p, pts[i]) <= dist(p, pts[i + 1])) and i or (i + 1)
          end
        end
      end
    end
    if bd > reach then return nil end
    return bd, bi
  end
end
M.segGrid = segGrid

-- (1.7.3, docs/plan-recce-speed.md item 6) How far from the organisers' line the build measures a node exactly.
-- An edge is kept when the mean of its two ends' and its middle's distances is within CORRIDOR_M, so a node or a
-- middle further than 3 x CORRIDOR_M cannot be part of a kept edge whatever the other two are (they are >= 0): it
-- needs no exact figure, only "too far", which is math.huge here. Inside the reach the grid's answer IS polyDist's
-- (the same segDist over every segment that can be that near), so every edge kept or dropped and every weight is
-- the same as measuring each node against every segment. NEAR_GRID = false measures every node the old way, which
-- tests/test_autorecce.lua uses to show the two give the same file.
M.NEAR_REACH_M = 3 * M.CORRIDOR_M
M.NEAR_CELL_M = 300.0
M.NEAR_GRID = true

-- The distance from p to the organisers' line, with `grid` (segGrid over the line) when there is one: exact within
-- `reach`, math.huge beyond it (or, with `exact`, polyDist's own answer beyond it).
local function lineDist(grid, p, kml, reach, exact)
  if not grid then return polyDist(p, kml) end
  local d = grid(p, reach)
  if d then return d end
  if exact then return polyDist(p, kml) end
  return huge
end

------------------------------------------------------------------------------------------ the graph

-- A min-heap for the A*, keyed by f.
local function heapPush(h, f, g, n)
  h[#h + 1] = { f = f, g = g, n = n }
  local i = #h
  while i > 1 do
    local p = floor(i / 2)
    if h[p].f <= h[i].f then break end
    h[p], h[i] = h[i], h[p]
    i = p
  end
end

local function heapPop(h)
  local top = h[1]
  local last = #h
  h[1] = h[last]
  h[last] = nil
  local i, n = 1, last - 1
  while true do
    local l, r, best = i * 2, i * 2 + 1, i
    if l <= n and h[l].f < h[best].f then best = l end
    if r <= n and h[r].f < h[best].f then best = r end
    if best == i then break end
    h[i], h[best] = h[best], h[i]
    i = best
  end
  return top
end

-- The window's node and edge rows, read tolerantly.
--
-- navgraph.py writes a node as the array [x, y, z, radius] and an edge as [inNode, outNode, oneWay, lanesOut,
-- lanesIn, speedMs, drivability, radius, ...] (its `build` docstring, verified on the branch). docs/ADDONS.md
-- describes the modding API's tables by name. Which of the two shapes api.roadGraph hands an add-on is not settled
-- upstream, so both are read: an array row by index, a table row by name. If the field layout changes, this is the
-- one place that has to follow it.
local function nodePos(n)
  if type(n) ~= 'table' then return nil end
  if n.x ~= nil then return n.x, n.y, n.z, n.radius end
  return n[1], n[2], n[3], n[4]
end

local function edgeEnds(e)
  if type(e) ~= 'table' then return nil end
  if e.inNode ~= nil then return e.inNode, e.outNode end
  return e[1], e[2]
end

-- The accumulated graph (nodes in lat / lon, edges as pairs of node names) weighted against the organisers' line
-- `kml` in the stage's frame:
--   { xy = { [name] = {x, y, z} }, nbr = { [name] = { [name] = {w, len} } }, near = { [name] = m off the line },
--     half = { [name] = the road's half width there, where the graph gave one },
--     ea, eb = the edges once each, for snapping; edges = how many }
-- fr: the stage's frame (M.frame), which places the lat / lon nodes.
--
-- The weighting is the Python's: a metre of road costs 1 + (d / NEAR_M)^2 metres, d being how far from the
-- organisers' line it lies, so the route prefers the road the organisers drew over a parallel one. An edge is
-- judged by its two ends and its middle (the Python cut every road into PIECE_M pieces to the same end: the graph's
-- nodes already sit every few metres along each smoothed arc, but a long straight is one edge, and its middle is
-- what says whether it runs away from the line). Direction is ignored, as in the tool: a rally stage is a closed
-- road, and the one-way field describes normal traffic.
--
-- `near` is exact up to NEAR_REACH_M and math.huge past it (see NEAR_REACH_M): only this function reads it.
function M.build(graph, kml, fr)
  local g = { xy = {}, nbr = {}, near = {}, half = {}, ea = {}, eb = {}, edges = 0 }
  local grid = M.NEAR_GRID and segGrid(kml, M.NEAR_CELL_M) or nil
  g.lineGrid = grid                -- (M.match measures the matched line's offset with it too)
  local reach = M.NEAR_REACH_M
  for name, n in pairs(graph.nodes or {}) do
    local lat, lon, alt = n.lat, n.lon, n.alt
    if lat ~= nil then
      local p = fr.xy(lat, lon)
      g.xy[name] = { x = p.x, y = p.y, z = alt, w = tonumber(n.radius) }
      g.near[name] = lineDist(grid, p, kml, reach)
      g.half[name] = (type(n.radius) == 'number' and n.radius > 0) and n.radius or nil
      g.nbr[name] = {}
    end
  end
  local seen = {}
  for _, e in ipairs(graph.edges or {}) do
    local a, b = edgeEnds(e)
    local pa, pb = a and g.xy[a], b and g.xy[b]
    -- (an edge clipped at a window's edge can name a node that window did not hand out; the windows overlap by
    --  twice the corridor, so the neighbouring one supplies it, and by here every window has been read. An edge
    --  whose node never arrived at all is dropped rather than guessed at.)
    if pa and pb and a ~= b then
      local k = (a < b) and (a .. '|' .. b) or (b .. '|' .. a)
      if not seen[k] then
        seen[k] = true
        local mid = { x = (pa.x + pb.x) / 2, y = (pa.y + pb.y) / 2 }
        local dm = (g.near[a] + g.near[b] + lineDist(grid, mid, kml, reach)) / 3
        if dm <= M.CORRIDOR_M then
          local len = dist(pa, pb)
          -- (r * r, not ^ 2: LuaJIT's interpreted pow and its compiled x * x can differ by one ulp, so the same
          --  edge built in an interpreted and a compiled trace could weigh differently)
          local r = dm / M.NEAR_M
          local w = len * (1 + r * r)
          g.nbr[a][b] = { w = w, len = len }
          g.nbr[b][a] = { w = w, len = len }
          g.edges = g.edges + 1
          g.ea[#g.ea + 1] = a
          g.eb[#g.eb + 1] = b
        end
      end
    end
  end
  return g
end

-- The road point nearest p within SNAP_M on an edge not across `direction` (more than ~60 degrees off):
-- { a, b, t, x, y, z } or nil. tools/auto_recce.py's Roads.snap.
function M.snap(g, p, direction)
  if g.edges == 0 then return nil end
  local dl = sqrt(direction.x * direction.x + direction.y * direction.y)
  if dl < 1e-9 then dl = 1e-9 end
  local bd, bi, bt = huge, nil, 0
  for i = 1, #g.ea do
    local a, b = g.xy[g.ea[i]], g.xy[g.eb[i]]
    local dx, dy = b.x - a.x, b.y - a.y
    local l2 = dx * dx + dy * dy
    if l2 < 1e-12 then l2 = 1e-12 end
    local t = ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2
    if t < 0 then t = 0 elseif t > 1 then t = 1 end
    local qx, qy = a.x + dx * t, a.y + dy * t
    local d = sqrt((qx - p.x) ^ 2 + (qy - p.y) ^ 2)
    -- (any road very close; further out only one running the line's way)
    local cos = abs(dx * direction.x + dy * direction.y) / sqrt(l2) / dl
    if cos >= 0.5 or d <= 8.0 then
      if d < bd then bd, bi, bt = d, i, t end
    end
  end
  if not bi or bd > M.SNAP_M then return nil end
  local a, b = g.xy[g.ea[bi]], g.xy[g.eb[bi]]
  return { a = g.ea[bi], b = g.eb[bi], t = bt, off = bd,
           x = a.x + (b.x - a.x) * bt, y = a.y + (b.y - a.y) * bt,
           z = (a.z and b.z) and (a.z + (b.z - a.z) * bt) or a.z or b.z,
           w = (a.w and b.w) and (a.w + (b.w - a.w) * bt) or a.w or b.w }
end

-- A time control's point (the organisers', dropped on a map by hand: often 6-15 m off the road, sometimes more) put
-- on the road beside it (1.6.2, issue #5: Black River-Camp's ATC tent stood half off the road): the nearest road
-- within CONTROL_SNAP_M, whichever way it runs -- the control's own road, not the stage's way. The matched file keeps
-- it under `controls` (M.match), and props.lua sets the control's boards and tent out from there: the game's road map
-- round the car can come in after they go down. { lat, lon (the organisers' point, which this was made from),
-- roadLat, roadLon, offM (how far off the road the point was), deg (the road's bearing there, either way) } or nil
-- (no road that near, among the roads the recce has: those within CORRIDOR_M of the stage).
M.CONTROL_SNAP_M = 30.0
function M.controlOnRoad(gr, fr, ctl)
  if type(ctl) ~= 'table' or type(ctl.lat) ~= 'number' or type(ctl.lon) ~= 'number' or gr.edges == 0 then return nil end
  local p = fr.xy(ctl.lat, ctl.lon)
  local bd, best = M.CONTROL_SNAP_M, nil
  for i = 1, #gr.ea do
    local a, b = gr.xy[gr.ea[i]], gr.xy[gr.eb[i]]
    local dx, dy = b.x - a.x, b.y - a.y
    local l2 = dx * dx + dy * dy
    if l2 > 1e-12 then
      local t = math.max(0, math.min(1, ((p.x - a.x) * dx + (p.y - a.y) * dy) / l2))
      local qx, qy = a.x + dx * t, a.y + dy * t
      local d = sqrt((qx - p.x) ^ 2 + (qy - p.y) ^ 2)
      if d <= bd then bd, best = d, { x = qx, y = qy, dx = dx, dy = dy } end
    end
  end
  if not best then return nil end
  local la, lo = fr.latlon(best.x, best.y)
  return { lat = ctl.lat, lon = ctl.lon, roadLat = round(la, 7), roadLon = round(lo, 7), offM = round(bd, 1),
           deg = round(math.deg(math.atan2(best.dx, best.dy)) % 360, 1) }
end

-- Cheapest way from snap s to snap g (A*): the polyline (with heights) and its length, or nil.
-- tools/auto_recce.py's Roads.route, including its two virtual nodes at the snap points.
function M.route(gr, s, t)
  if (s.a == t.a and s.b == t.b) or (s.a == t.b and s.b == t.a) then
    local p0 = { x = s.x, y = s.y, z = s.z, w = s.w }
    local p1 = { x = t.x, y = t.y, z = t.z, w = t.w }
    return { p0, p1 }, dist(p0, p1)
  end
  local START, GOAL = '\1start', '\1goal'
  local p0 = { x = s.x, y = s.y }
  local p1 = { x = t.x, y = t.y }
  -- the cost per metre of the edge each snap sits on, so stepping onto the road costs what that road costs
  local function perM(a, b)
    local e = gr.nbr[a] and gr.nbr[a][b]
    if e and e.len > 1e-9 then return e.w / e.len end
    return 1.0
  end
  local k0 = perM(s.a, s.b)
  local fromStart = { { s.a, k0 * dist(p0, gr.xy[s.a]) }, { s.b, k0 * dist(p0, gr.xy[s.b]) } }
  local k1 = perM(t.a, t.b)
  local intoGoal = { [t.a] = k1 * dist(p1, gr.xy[t.a]), [t.b] = k1 * dist(p1, gr.xy[t.b]) }

  local function h(n)
    local q = gr.xy[n]
    return sqrt((q.x - p1.x) ^ 2 + (q.y - p1.y) ^ 2)
  end

  local best = { [START] = 0.0 }
  local came = {}
  local heap = {}
  heapPush(heap, 0.0, 0.0, START)
  while #heap > 0 do
    local top = heapPop(heap)
    local n, gn = top.n, top.g
    if n == GOAL then break end
    if gn <= (best[n] or huge) then
      if n == START then
        for _, it in ipairs(fromStart) do
          local m, w = it[1], it[2]
          local ng = gn + w
          if ng < (best[m] or huge) then
            best[m], came[m] = ng, START
            heapPush(heap, ng + h(m), ng, m)
          end
        end
      else
        for m, e in pairs(gr.nbr[n] or {}) do
          local ng = gn + e.w
          if ng < (best[m] or huge) then
            best[m], came[m] = ng, n
            heapPush(heap, ng + h(m), ng, m)
          end
        end
        local into = intoGoal[n]
        if into then
          local ng = gn + into
          if ng < (best[GOAL] or huge) then
            best[GOAL], came[GOAL] = ng, n
            heapPush(heap, ng, ng, GOAL)
          end
        end
      end
    end
  end
  if came[GOAL] == nil then return nil, nil end
  local path, n = {}, GOAL
  while n ~= START do
    n = came[n]
    if n ~= START then path[#path + 1] = n end
  end
  local pts = { { x = s.x, y = s.y, z = s.z, w = s.w } }
  for i = #path, 1, -1 do
    local q = gr.xy[path[i]]
    pts[#pts + 1] = { x = q.x, y = q.y, z = q.z, w = q.w }
  end
  pts[#pts + 1] = { x = t.x, y = t.y, z = t.z, w = t.w }
  local total = 0
  for i = 1, #pts - 1 do total = total + dist(pts[i], pts[i + 1]) end
  return pts, total
end

-- Walking from node n through m, the road turning least at each node: its way at JUNCTION_LOOK_M from n, how far
-- it goes (up to SIDE_ROAD_MIN_M; less at a dead end), and the road's half width there (nil where the graph gave
-- none). tools/auto_recce.py's Roads.branch, which lives in junctions.lua now so the live road map's finder walks
-- a side road the same way.
function M.branch(gr, n, m)
  return junctions.branch(gr.xy, gr.nbr, gr.half, n, m)
end

-- The junctions along the matched line (res, every OUT_STEP_M; flags: 1 on a stretch with no road), each
-- { along, kind, side, inDeg, outDeg, sides = { { deg, halfW }... } } (junctions.lua says what each is) with kind
-- 'turn' (the stage turns there), 'straight' (on past a side road) or 'fork' (side 'left' / 'right', the way the
-- stage keeps). tools/auto_recce.py's landmarks(), its bridge half left out (M.BRIDGES_NOT_AVAILABLE); the rule for
-- one junction is junctions.judge, shared with the live road map's finder.
-- (F52, GitHub #78) The organisers' line mostly begins at the start board, and a stage often starts right where it
-- turns off another road: that junction is then the line's first point, or a few metres before it, and the test
-- above (a node on the line, not at its first point) never saw it -- the first junction had no tape. A node within
-- START_JUNCTION_M of the first point, at it or behind it (no more than START_JUNCTION_SIDE_M to the side of the
-- line's first stretch carried back), is the stage's first junction, at along 0, the stage taken as coming in
-- straight on.
M.START_JUNCTION_M = 10.0
M.START_JUNCTION_SIDE_M = 3.0
function M.junctions(gr, res, resAlong, flags)
  local out = {}
  if gr.edges == 0 or #res < 3 then return out end
  local nearLine = segGrid(res, 25.0)
  local look = math.max(1, floor(M.JUNCTION_LOOK_M / M.OUT_STEP_M))
  local r1, rf = res[1], res[math.min(#res, 1 + look)]
  local fx, fy = rf.x - r1.x, rf.y - r1.y
  local fl = math.sqrt(fx * fx + fy * fy)
  -- nodes with three or more roads, on the line itself (not merely near one of its points)
  local cand = {}
  for n, nbrs in pairs(gr.nbr) do
    local deg = 0
    for _ in pairs(nbrs) do deg = deg + 1 end
    if deg >= 3 then
      local p = gr.xy[n]
      local d, k = nearLine(p, M.ON_LINE_M)
      -- (flags[k] ~= 1, not `not flags[k]`: the flag is 0 or 1 as the file carries it, and 0 is true in Lua -- the
      --  Python's `if flags[k]: continue` does not port across as it stands, and written that way this rejected
      --  every junction on every stage)
      if d and k and flags[k] ~= 1 and k > 1 and k < #res then
        cand[#cand + 1] = { s = resAlong[k], n = n, k = k }
      elseif flags[1] ~= 1 and fl > 1e-6 and dist(p, r1) <= M.START_JUNCTION_M then
        local ax = ((p.x - r1.x) * fx + (p.y - r1.y) * fy) / fl
        local side = math.abs((p.x - r1.x) * fy - (p.y - r1.y) * fx) / fl
        if ax <= M.ON_LINE_M and side <= M.START_JUNCTION_SIDE_M then
          cand[#cand + 1] = { s = 0, n = n, k = 1, start = true }
        end
      end
    end
  end
  table.sort(cand, function(p, q) if p.s ~= q.s then return p.s < q.s end return p.n < q.n end)
  local last = -huge
  for _, c in ipairs(cand) do
    if c.s - last >= M.JUNCTION_GAP_M then
      local p = gr.xy[c.n]
      local a = res[math.max(1, c.k - look)]
      local b = res[math.min(#res, c.k + look)]
      local wIn = { x = p.x - a.x, y = p.y - a.y }
      local wOut = { x = b.x - p.x, y = b.y - p.y }
      if c.start then wIn = { x = fx, y = fy } end      -- (nothing of the line before it: straight on)
      local ways = {}
      for m in pairs(gr.nbr[c.n]) do
        local way, len, halfW = M.branch(gr, c.n, m)
        ways[#ways + 1] = { m = m, way = way, len = len, halfW = halfW }
      end
      -- (the stage frame is x east, y north, so the bearings junctions.judge gives are compass bearings as they are)
      local j = junctions.judge(wIn, wOut, ways)
      if j then
        last = c.s
        j.along = c.s
        j.half = gr.half and gr.half[c.n]       -- (the stage road's own half width there: the file's eighth entry)
        out[#out + 1] = j
      end
    end
  end
  return out
end

------------------------------------------------------------------------------------------ the matching

-- Fill in the heights of points that have none (the stretches taken from the organisers' line, which no road gave a
-- height): interpolated along the line between the road height at each end, and held level past the last road
-- height at either end of the stage. The Python sampled BeamNG.Earth's DEM here; this is the one height this recce
-- makes up, inside a stretch already flagged so no notes are called on it.
local function fillHeights(pts)
  local n = #pts
  local first = nil
  for i = 1, n do if pts[i].z then first = i break end end
  if not first then return end           -- (no height anywhere: the file is written without them, as z nil -> 0)
  for i = 1, first - 1 do pts[i].z = pts[first].z end
  local i = first
  while i <= n do
    if pts[i].z then
      local j = i + 1
      while j <= n and not pts[j].z do j = j + 1 end
      if j > n then
        for k = i + 1, n do pts[k].z = pts[i].z end
        break
      end
      local span, z0, z1 = 0, pts[i].z, pts[j].z
      for k = i, j - 1 do span = span + dist(pts[k], pts[k + 1]) end
      if span > 1e-9 then
        local acc = 0
        for k = i + 1, j - 1 do
          acc = acc + dist(pts[k - 1], pts[k])
          pts[k].z = z0 + (z1 - z0) * (acc / span)
        end
      else
        for k = i + 1, j - 1 do pts[k].z = z0 end
      end
      i = j
    else
      i = i + 1
    end
  end
end

-- The matched line's heights (res, in the stage's frame fr; flags: 1 on a stretch with no road) from the ground the
-- windows' rays kept (rays: { lat, lon, alt }, M.sampleRays): each point on a road has the offset of the nearest
-- within RAY_SNAP_M from its graph height, and takes that offset smoothed over RAY_BLEND_N points either side.
-- Returns how many points had a ray.
function M.rayHeights(res, flags, rays, fr)
  if type(rays) ~= 'table' or #rays == 0 then return 0 end
  local cell, grid = M.RAY_SNAP_M, {}
  for _, r in ipairs(rays) do
    local p = fr.xy(r[1], r[2])
    local kk = floor(p.x / cell) .. ':' .. floor(p.y / cell)
    grid[kk] = grid[kk] or {}
    local g = grid[kk]
    g[#g + 1] = { x = p.x, y = p.y, z = r[3] }
  end
  local off, n = {}, 0
  for k, p in ipairs(res) do
    if flags[k] == 0 and p.z then
      local best, bz = M.RAY_SNAP_M * M.RAY_SNAP_M, nil
      local cx, cy = floor(p.x / cell), floor(p.y / cell)
      for dx = -1, 1 do
        for dy = -1, 1 do
          for _, q in ipairs(grid[(cx + dx) .. ':' .. (cy + dy)] or {}) do
            local d = (q.x - p.x) ^ 2 + (q.y - p.y) ^ 2
            if d <= best then best, bz = d, q.z end
          end
        end
      end
      if bz and abs(bz - p.z) <= M.RAY_MAX_OFF_M then
        off[k] = bz - p.z
        n = n + 1
      end
    end
  end
  -- (inside a run of rays, a point with none -- a ray on both sides within RAY_BLEND_N -- takes the offset between
  --  theirs; then smoothed, the points with none counted as 0: past a run's last ray the offset fades to 0)
  local w, sigma = M.RAY_BLEND_N, math.max(0.5, M.RAY_BLEND_N / 2)
  local function usable(m) return res[m] and flags[m] == 0 and res[m].z end
  local fill = {}
  for k in ipairs(res) do
    if usable(k) and not off[k] then
      local kl, kr
      for d = 1, w do
        local m = k - d
        if not usable(m) then break end
        if off[m] then kl = m break end
      end
      for d = 1, w do
        local m = k + d
        if not usable(m) then break end
        if off[m] then kr = m break end
      end
      if kl and kr then fill[k] = off[kl] + (off[kr] - off[kl]) * (k - kl) / (kr - kl) end
    end
  end
  for k, o in pairs(fill) do off[k] = o end
  local new = {}
  for k, p in ipairs(res) do
    if usable(k) then
      local s, ws = 0, 0
      for d = -w, w do
        local m = k + d
        if usable(m) then
          local wt = math.exp(-0.5 * (d / sigma) ^ 2)
          s, ws = s + wt * (off[m] or 0), ws + wt
        end
      end
      new[k] = p.z + (ws > 0 and s / ws or 0)
    end
  end
  for k, z in pairs(new) do res[k].z = z end
  return n
end

-- Where the road gets narrower along the matched line (res, every OUT_STEP_M, each sample's half width `w` off the
-- road graph's node radius; flags: 1 on a stretch with no road): the distances along it, at most one per
-- NARROW_GAP_M. A narrowing is the road's half width over the NARROW_AFTER_M ahead at most NARROW_RATIO of what it
-- was over the NARROW_BEFORE_M behind, and at least NARROW_DROP_M less -- in practice a two-lane road becoming one
-- lane, which is what the map's widths can tell (they come from its lane counts, not from a measured verge).
M.NARROW_BEFORE_M = 200.0
M.NARROW_AFTER_M = 100.0
M.NARROW_RATIO = 0.7
M.NARROW_DROP_M = 1.0
M.NARROW_GAP_M = 300.0
function M.narrows(res, resAlong, flags)
  local n = #res
  local nb, na = floor(M.NARROW_BEFORE_M / M.OUT_STEP_M + 0.5), floor(M.NARROW_AFTER_M / M.OUT_STEP_M + 0.5)
  local function mean(a, b)
    if a < 1 or b > n then return nil end
    local s = 0
    for k = a, b do
      if res[k].w == nil or (flags and flags[k] == 1) then return nil end
      s = s + res[k].w
    end
    return s / (b - a + 1)
  end
  local out, last = {}, -huge
  for k = nb + 1, n - na do
    if resAlong[k] - last >= M.NARROW_GAP_M then
      local before, after = mean(k - nb, k - 1), mean(k, k + na - 1)
      -- (and the road narrow at k itself: the mean ahead dips before the road does)
      if before and after and after <= before * M.NARROW_RATIO and before - after >= M.NARROW_DROP_M
         and res[k].w <= before * M.NARROW_RATIO then
        out[#out + 1] = resAlong[k]
        last = resAlong[k]
      end
    end
  end
  return out
end

-- Match a stage's map line onto an accumulated road graph. Pure: no game, no files.
--   stage: the event's stage ({ id, line = { { lat, lon }... } })
--   graph: { nodes = { [name] = { lat, lon, alt, radius } }, edges = { { a, b } | { inNode =, outNode = } ... } }
-- Returns the matched file's table (the same keys tools/auto_recce.py writes), or nil and why.
-- The longest road route accepted between two snapped waypoints `span` apart along the organisers' line. It grows
-- with how far each snap is off the line, since a road that far out runs that much further (out and back) than the
-- line between them.
function M.detourLimit(span, s, t)
  return M.DETOUR_MAX * (span + (s and s.off or 0) + (t and t.off or 0)) + 100
end

function M.match(stage, graph, info)
  info = info or {}
  local line = stage.line
  if type(line) ~= 'table' or #line < 2 then return nil, 'the stage has no map line' end
  local t0 = M.clock()
  local fr = M.frame(line[1][1], line[1][2])
  local kml = {}
  for i, p in ipairs(line) do kml[i] = fr.xy(p[1], p[2]) end
  local kmlCum = 0
  for i = 1, #kml - 1 do kmlCum = kmlCum + dist(kml[i], kml[i + 1]) end

  local gr = M.build(graph, kml, fr)
  local wps, along = M.resample(kml, M.WAYPOINT_M)
  local fine, fineAlong = M.resample(kml, 5.0)

  -- the line's direction at s (over 20 m: its own points can be hundreds of metres apart)
  local function tangent(s)
    local function nearest(target)
      local bi, bd = 1, huge
      for k = 1, #fineAlong do
        local d = abs(fineAlong[k] - target)
        if d < bd then bi, bd = k, d end
      end
      return bi
    end
    local i0, i1 = nearest(s - 10), nearest(s + 10)
    if i1 == i0 then
      i1 = math.min(#fine, i0 + 1)
      i0 = math.max(1, i1 - 1)
    end
    return { x = fine[i1].x - fine[i0].x, y = fine[i1].y - fine[i0].y }
  end

  -- each waypoint on a road beside it, aligned with the line there
  local snaps = {}
  for i, p in ipairs(wps) do snaps[i] = M.snap(gr, p, tangent(along[i])) end

  -- Where the organisers' line is a long straight (SPARSE_M or more between two of its own points), the road it
  -- stands for can wander far off it and the waypoints there miss it. A run of missed waypoints there is bridged
  -- by routing from the matched road before it to the matched road after it, where that route is within the
  -- detour limit: the shortest way along the roads, so never out along a spur and back. A well-drawn line keeps its
  -- gaps (a stage on a track that is not on the map is not moved onto a road beside it).
  local kmlAlong = { 0 }
  for k = 2, #kml do kmlAlong[k] = kmlAlong[k - 1] + dist(kml[k - 1], kml[k]) end
  local function sparse(s0, s1)
    for k = 2, #kml do
      if kmlAlong[k] > s0 and kmlAlong[k - 1] < s1 and kmlAlong[k] - kmlAlong[k - 1] >= M.SPARSE_M then return true end
    end
    return false
  end
  local bridged = {}     -- [i] = the route from waypoint i over the missed run to the next one on a road
  do
    local i = 1
    while i < #wps do
      if snaps[i] ~= nil and snaps[i + 1] == nil then
        local j = i + 1
        while j <= #wps and snaps[j] == nil do j = j + 1 end
        if j <= #wps and sparse(along[i], along[j]) then
          local pts, length = M.route(gr, snaps[i], snaps[j])
          if pts ~= nil and length <= M.detourLimit(along[j] - along[i], snaps[i], snaps[j]) then
            bridged[i] = { j = j, pts = pts }
          end
        end
        i = j
      else
        i = i + 1
      end
    end
  end

  local out, gaps, gapIdx = {}, {}, {}

  local function add(pts)
    for _, p in ipairs(pts) do
      if #out == 0 or dist(out[#out], p) > 0.05 then
        out[#out + 1] = { x = p.x, y = p.y, z = p.z, w = p.w }
      end
    end
  end

  local function kmlBetween(s0, s1)
    local pts = {}
    for k = 1, #fine do
      if fineAlong[k] >= s0 and fineAlong[k] <= s1 then pts[#pts + 1] = fine[k] end
    end
    return pts
  end

  -- the organisers' line from s0 to s1, eased in from the road point before it and out to the road point after it
  -- over BLEND_M (no sudden kink where a hand-drawn line meets the road: that would be a phantom hairpin)
  local function addGap(s0, s1, fromPt, toPt)
    local pts = kmlBetween(s0, s1)
    if #pts == 0 then return end
    local o0 = fromPt and { x = fromPt.x - pts[1].x, y = fromPt.y - pts[1].y } or { x = 0, y = 0 }
    local o1 = toPt and { x = toPt.x - pts[#pts].x, y = toPt.y - pts[#pts].y } or { x = 0, y = 0 }
    local total = 0
    for k = 1, #pts - 1 do total = total + dist(pts[k], pts[k + 1]) end
    local eased, acc = {}, 0
    for k = 1, #pts do
      if k > 1 then acc = acc + dist(pts[k - 1], pts[k]) end
      local w0 = math.max(0.0, 1 - acc / M.BLEND_M)
      local w1 = math.max(0.0, 1 - (total - acc) / M.BLEND_M)
      eased[k] = { x = pts[k].x + o0.x * w0 + o1.x * w1, y = pts[k].y + o0.y * w0 + o1.y * w1 }
    end
    local first = #out + 1
    add(eased)
    gapIdx[#gapIdx + 1] = { first, #out }
  end

  local i, n = 1, #wps
  while i < n do
    if snaps[i] == nil then
      -- no road near this waypoint: the organisers' line up to the next waypoint on a road
      local j = i + 1
      while j < n and snaps[j] == nil do j = j + 1 end
      gaps[#gaps + 1] = { along[i], along[j] }
      addGap(along[i], along[j], out[#out], snaps[j])
      i = j
    elseif bridged[i] then
      add(bridged[i].pts)
      i = bridged[i].j
    elseif snaps[i + 1] == nil then
      -- (the next one has no road: go straight on along the organisers' line from here)
      local k = i + 1
      while k < n and snaps[k] == nil do k = k + 1 end
      gaps[#gaps + 1] = { along[i], along[k] }
      add({ snaps[i] })
      addGap(along[i], along[k], snaps[i], snaps[k])
      i = k
    else
      local j = i + 1
      local pts, length = M.route(gr, snaps[i], snaps[j])
      local span = along[j] - along[i]
      if pts == nil or length > M.detourLimit(span, snaps[i], snaps[j]) then
        gaps[#gaps + 1] = { along[i], along[j] }
        add({ snaps[i] })
        addGap(along[i], along[j], snaps[i], snaps[j])
      else
        add(pts)
      end
      i = j
    end
  end
  if #out < 2 then return nil, 'no roads found near the stage' end
  -- (a waypoint's road point on a spur beside the stage's road, a few metres past a junction or behind the one
  --  before it: the routes either side of it go out to it and back the same way, which the co-driver would call as
  --  hairpins. The out-and-back dropped (geo.foldBacks), the gaps' indices moved with it)
  do
    local keep, dropped = geo.foldBacks(out)
    if dropped > 0 then
      local newIdx, kept, k = {}, {}, 1
      for idx = 1, #out do
        while keep[k + 1] and keep[k + 1] <= idx do k = k + 1 end
        newIdx[idx] = k
      end
      for m, idx in ipairs(keep) do kept[m] = out[idx] end
      out = kept
      -- (a gap wholly inside the stretch dropped is gone with it)
      local moved = {}
      for _, gi in ipairs(gapIdx) do
        if newIdx[gi[2]] > newIdx[gi[1]] then moved[#moved + 1] = { newIdx[gi[1]], newIdx[gi[2]] } end
      end
      gapIdx = moved
    end
  end

  local outCum = { 0 }
  for k = 1, #out - 1 do outCum[k + 1] = outCum[k] + dist(out[k], out[k + 1]) end
  local gapRanges = {}
  for _, gi in ipairs(gapIdx) do gapRanges[#gapRanges + 1] = { outCum[gi[1]], outCum[gi[2]] } end
  fillHeights(out)

  local res, resAlong = M.resample(out, M.OUT_STEP_M)
  local flags = {}
  for k = 1, #res do
    flags[k] = 0
    for _, gp in ipairs(gapRanges) do
      if resAlong[k] >= gp[1] and resAlong[k] <= gp[2] then flags[k] = 1 break end
    end
  end
  -- (the ground the windows' rays found, on the road, in place of the graph's heights between its nodes)
  info.rayHeights = M.rayHeights(res, flags, graph.rays, fr)
  local latLon = {}
  for k = 1, #res do
    local la, lo = fr.latlon(res[k].x, res[k].y)
    latLon[k] = { la, lo }
  end
  local juncs = M.junctions(gr, res, resAlong, flags)
  local narrows = M.narrows(res, resAlong, flags)

  -- (a landmark's place on the matched line, as lat / lon: the mod finds it on whichever line the stage runs on)
  local function ll(s)
    local k = math.min(#resAlong, math.max(1, floor(s / M.OUT_STEP_M + 0.5) + 1))
    return round(latLon[k][1], 7), round(latLon[k][2], 7)
  end

  local total, gapM = 0, 0
  for k = 1, #res - 1 do total = total + dist(res[k], res[k + 1]) end
  for _, gp in ipairs(gaps) do gapM = gapM + (gp[2] - gp[1]) end
  -- (the grid with polyDist behind it beyond its reach: the same figure, without every point of the matched line
  --  measured against every segment of the organisers' line)
  local maxOff = 0
  for k = 1, #res do
    local d = lineDist(gr.lineGrid, res[k], kml, M.CORRIDOR_M, true)
    if d > maxOff then maxOff = d end
  end

  local points = {}
  for k = 1, #res do
    local p = { round(latLon[k][1], 7), round(latLon[k][2], 7),
                round((res[k].z or 0) + M.HEIGHT_OFFSET_M, 2) }
    if flags[k] == 1 then p[4] = 1 end           -- (runner.lua reads p[4] == 1 as "no notes along here")
    points[k] = p
  end
  -- What the line says about itself, kept with it: how many corners the co-driver will call on it and how much
  -- height it gains and loses, so the menu's stage page has them without measuring the line again on every look
  -- (lineStats.lua). Two keys tools/auto_recce.py does not write, which is why a line that has none is measured
  -- once on the first look instead (events.lineFigures) -- so a line is never lost over a figure, and this is left
  -- out rather than raised if it cannot be had.
  local okFig, fig = pcall(lineStats.of, points, stage)
  if not (okFig and fig) then fig = {} end
  local gapsOut = {}
  for k, gp in ipairs(gaps) do gapsOut[k] = { round(gp[1], 1), round(gp[2], 1) } end
  local juncOut = {}
  for k, j in ipairs(juncs) do
    local la, lo = ll(j.along)
    juncOut[k] = junctions.encode(j, la, lo)     -- [lat, lon, kind, side, inDeg, outDeg, [[sideDeg, halfW]...], half]
  end
  local narrowOut = {}
  for k, s in ipairs(narrows) do
    local la, lo = ll(s)
    narrowOut[k] = { la, lo }
  end

  -- (the time control before the start and the stop control after the finish, on their roads: M.controlOnRoad)
  local ctlOut = nil
  for _, k in ipairs({ 'atc', 'stop' }) do
    local c = M.controlOnRoad(gr, fr, (stage.controls or {})[k])
    if c then
      ctlOut = ctlOut or {}
      ctlOut[k] = c
    end
  end

  -- (format 2: the junctions keep their roads -- junctions.lua. events.lua reads format 1 files as before.)
  return {
    controls = ctlOut,
    format = 2,
    recceVersion = M.VERSION,
    stage = stage.id,
    source = M.SOURCE,
    date = os.date('!%Y-%m-%dT%H:%M:%SZ'),
    mapKey = events.mapKey(line),
    lengthM = round(total, 1),
    mapLineM = round(kmlCum, 1),
    corners = fig.corners,
    figures = fig.figures,
    gainM = fig.gainM,
    lossM = fig.lossM,
    gaps = gapsOut,
    gapM = round(gapM, 1),
    maxOffMapLineM = round(maxOff, 1),
    -- `cells` is how many map cells tools/auto_recce.py read off disk to build its own graph. Nothing in the
    -- road-graph window says how many cells went into it, and this recce never reads a cell itself, so there is no
    -- honest number to put here: 0 means "not known from in the game", and `source` says which recce wrote the
    -- file. It is kept rather than dropped so a matched file has one shape whichever recce made it.
    cells = 0,
    roadEdges = gr.edges,
    seconds = round(M.clock() - t0, 1),
    junctions = juncOut,
    bridges = {},                      -- M.BRIDGES_NOT_AVAILABLE: not "no bridges on this stage"
    -- (where the road gets narrower, as lat / lon, a key tools/auto_recce.py does not write: it has no widths.
    --  events.landmarks reads it as the "narrows" call; a file without it just has none)
    narrows = narrowOut,
    points = points,
  }
end

------------------------------------------------------------------------------------------ the windows

-- The windows that cover a stage's corridor: { { lat, lon } ... }, as few as will do. Each window is a square of
-- `radius` half size, and only its inner part is trusted -- a road CORRIDOR_M off the line has to be inside the
-- window too, or the route round that stretch would be matched against roads that were merely cut off by the
-- window's edge. So the step along the line is (radius - CORRIDOR_M), walked greedily.
function M.plan(line, radius)
  radius = math.min(radius or M.RADIUS_M, M.MAX_RADIUS_M)
  local inner = radius - M.CORRIDOR_M
  if inner < M.COVER_SAMPLE_M then return nil, 'the window radius leaves no room for the corridor' end
  local fr = M.frame(line[1][1], line[1][2])
  local pts = {}
  for i, p in ipairs(line) do pts[i] = fr.xy(p[1], p[2]) end
  local walk = M.resample(pts, M.COVER_SAMPLE_M)
  local out = {}
  local centre = nil
  for _, p in ipairs(walk) do
    if centre == nil or abs(p.x - centre.x) > inner or abs(p.y - centre.y) > inner then
      centre = { x = p.x, y = p.y }
      local la, lo = fr.latlon(p.x, p.y)
      out[#out + 1] = { lat = la, lon = lo, x = p.x, y = p.y }
    end
  end
  return out, nil, radius, inner
end

-- Is the whole stage inside a window that came back complete? true, or false and how many metres of it are not.
-- The third return is the length walked, so a caller can tell "a stretch of it" from "none of it".
--
-- This is the record requirement 3 of the 1.3.0 plan asks for, and the only thing standing between a half-covered
-- stage and a file that looks runnable: events.lineValid checks a line has two points and nothing more, the mod
-- reads `gapM` for the menu's wording but never `gaps`, and the runner would happily drive the car off the end of a
-- line that stopped at the edge of the last window it managed to read. A stretch with no road is a different thing
-- and is allowed -- it is filled from the organisers' line and flagged. A stretch never looked at is not.
function M.coverage(line, windows, inner)
  local fr = M.frame(line[1][1], line[1][2])
  local pts = {}
  for i, p in ipairs(line) do pts[i] = fr.xy(p[1], p[2]) end
  local walk, walkAlong = M.resample(pts, M.COVER_SAMPLE_M)
  local total = walkAlong[#walkAlong] or 0
  local uncovered = 0
  for k, p in ipairs(walk) do
    local ok = false
    for _, w in ipairs(windows) do
      if w.complete and abs(p.x - w.x) <= inner and abs(p.y - w.y) <= inner then ok = true break end
    end
    if not ok then
      local a = (k > 1) and (walkAlong[k] - walkAlong[k - 1]) or 0
      local b = (k < #walk) and (walkAlong[k + 1] - walkAlong[k]) or 0
      uncovered = uncovered + (a + b) / 2
    end
  end
  if uncovered <= 0 then return true, 0, total end
  return false, uncovered, total
end

------------------------------------------------------------- the stage as a corridor someone could download

M.CORRIDOR_STEP_M = 30.0    -- the line decimated to a point every this far before it goes out as a route

-- The stage's line as the points of a route corridor: { { lat, lon } ... }, one point every `stepM` along it.
-- Nothing here downloads anything or knows how to; this is the shape a downloader would be handed.
--
-- Pairs rather than named fields, and checked against the call rather than chosen: BeamNG.Earth's
-- `api.areaPlan(points, ...)` documents `points: { { lat, lon }, ... }` ("api.gpsRoute().points is exactly this
-- shape"), and a stage's own `line` is pairs too. Returning { lat = , lon = } would mean a conversion at every
-- boundary and one more place to get the order wrong.
--
-- **Decimated rather than sent as it is**, and the reason is the saved-area tool's own storage rather than the wire:
-- BeamNG.Earth persists a route area's points VERBATIM into `<cache>/areas/areas.json`, re-validates every one of
-- them on each load, and rewrites that file whenever any area changes. The longest line in this user's set
-- resamples to about 9,800 points -- some 250 KB of JSON carried for the life of the area, re-read at every server
-- start. At 30 m the same stage is a few hundred points and the ground asked for is the same: `CELL_RING = 2`
-- dilates any corridor into a band about 7 km wide before a tile is fetched, which swallows the difference. (In
-- bytes a bounding box and a 300 m corridor are near enough the same too -- measured over 116 real stages, a box
-- costs 1.03x at the median and never worse than 2.0x. The corridor is still the right request: it describes the
-- ground the stage crosses rather than claiming a county because a stage runs diagonally across one.)
--
-- The line's own two ends are always kept (M.resample), because a corridor that stopped short of the flying finish
-- would leave the one stretch a player notices uncached.
function M.corridor(line, stepM)
  if type(line) ~= 'table' or #line < 2 then return nil, 'a corridor needs a line of at least two points' end
  local step = stepM or M.CORRIDOR_STEP_M
  if type(step) ~= 'number' or step <= 0 then return nil, 'a corridor needs a step in metres' end
  local fr = M.frame(line[1][1], line[1][2])
  local pts = {}
  for i, q in ipairs(line) do pts[i] = fr.xy(q[1], q[2]) end
  local walk = M.resample(pts, step)
  local out = {}
  for i, q in ipairs(walk) do
    local la, lo = fr.latlon(q.x, q.y)
    out[i] = { la, lo }
  end
  return out
end

------------------------------------------------------------------------------------------ running one

local job = nil        -- { event, stage, plan, windows, graph, i, done, radius, inner, tries, gen }
local gen = 0

-- (a job a live run started for itself, liveRecce.startWhole, is not "an auto recce under way" to the menu: it has
--  no button, nothing on the page and is stopped by the run. busy(): any job at all, for whoever starts one)
function M.active() return job ~= nil and not job.run end
function M.busy() return job ~= nil end
function M.markRun() if job then job.run = true end end

-- How far along the auto recce is: { windows, done, stage, event }, or nil.
function M.progress()
  if not job then return nil end
  return { windows = #job.plan, done = job.i - 1, stage = job.stage.id, event = job.event.id }
end

-- (1.7.3) Every frame (main.lua onUpdate): a window waiting out RETRY_DELAY_S is asked again once the wait is over.
function M.update()
  if job and earth.roadGraphUpdate then earth.roadGraphUpdate() end
  local j = job
  -- (a window's rays, RAY_BUDGET a frame, then on)
  if j and j.rayWait then
    if M.rayStep(j, M.RAY_BUDGET) then M.windowDone(j) end
    return
  end
  if not (j and j.retryAt) or M.wall() < j.retryAt then return end
  j.retryAt = nil
  M.ask(j.i)
end

function M.cancel(run)
  if not job then return false end
  if job.run and not run then return false end     -- (the run's own: only the run stops it)
  gen = gen + 1                      -- (a window still in flight answers into nothing)
  job = nil
  if earth.roadGraphHome then earth.roadGraphHome() end   -- (a walk: the car back where it was)
  return true
end

-- done(ok, matched, why, how). `how` is the ending in figures, for the page that has to colour and word it:
-- { kind = M.DONE / PARTIAL / NODATA / FAILED, windows, done, withData, shortM, event, stage }. `extra` is merged
-- into it, so each ending adds only the numbers it knows (the metres with no data, the windows that had any).
local function finish(ok, result, why, kind, extra)
  local j = job
  job = nil
  gen = gen + 1
  -- (a walk that ended early: the car back where it was. After the last window it is home already, and this is a
  --  no-op)
  -- (in a full rally's prep the next stage takes the car away at once: forgotten there, not taken back)
  if M.noHome and M.noHome() then pcall(earth._roadWalk.reset)
  elseif earth.roadGraphHome then earth.roadGraphHome() end
  local how = nil
  if j then
    local withData = 0
    for _, w in ipairs(j.plan) do if w.complete then withData = withData + 1 end end
    how = { kind = kind or (ok and M.DONE or M.FAILED), windows = #j.plan,
            done = math.min((j.i or 1) - 1, #j.plan), withData = withData,
            event = j.event and j.event.id, stage = j.stage and j.stage.id,
            -- (item 7: the windows' wall seconds, from the first asked to the last answered, and the match's)
            windowsS = j.t0 and ((j.tWin or M.wall()) - j.t0) or nil, matchS = j.matchS }
    for k, v in pairs(extra or {}) do how[k] = v end
  end
  if j and j.done then
    local okCall, err = pcall(j.done, ok, result, why, how)
    if not okCall then log('E', 'earthRally', 'auto recce: the callback failed: ' .. tostring(err)) end
  end
  return ok
end

-- Write the matched file, once, whole. Through events.saveMatched so the read cache in events.lua is updated with
-- it: without that the menu and the runner would go on seeing "no matched line" until the next Reload.
local function write(j, m)
  local okWrite, err = pcall(events.saveMatched, j.event.id, j.stage.id, m)
  if not okWrite then
    return finish(false, nil, 'the matched line could not be written: ' .. tostring(err), M.FAILED)
  end
  log('I', 'earthRally', string.format(
    'auto recce: %s matched, %.1f km (map line %.1f km), %.0f m with no road in %d stretch(es), %d junction(s), %d window(s)',
    j.stage.id, m.lengthM / 1000, m.mapLineM / 1000, m.gapM, #m.gaps, #m.junctions, #j.plan))
  return finish(true, m, nil, M.DONE)
end

local function matchAndWrite(j)
  j.tWin = M.wall()
  local covered, shortM, totalM = M.coverage(j.stage.line, j.plan, j.inner)
  if not covered then
    -- (never a partial line: BeamNG.Earth downloads nothing for a road-graph window, so the cells for this stretch
    --  are simply not on this computer yet -- driving near them, or a recce, is what fixes it)
    -- None of it covered at all is a different sentence and a different colour to a stretch of it: the player has
    -- simply never been over this ground, which is ordinary and not a fault (M.NODATA, a grey line in the menu).
    local whole = shortM >= (totalM or 0) - M.COVER_SAMPLE_M
    return finish(false, nil, string.format(
      '%.0f m of the stage has no map data on this computer yet: nothing written', shortM),
      whole and M.NODATA or M.PARTIAL, { shortM = shortM, totalM = totalM })
  end
  -- Covered by windows, but no roads came in them: nothing to match against. A line matched off an empty graph is
  -- the organisers' own line end to end with every point flagged, which is worse than writing nothing -- the stage
  -- would show amber ("recce recommended") instead of red, as though an auto recce had achieved something, and it
  -- would be driven with no notes anywhere. (In game, 2026-11-13: three complete windows, 0 nodes in each, 4106 m
  -- of a 4.1 km stage written as one gap.)
  if next(j.graph.nodes) == nil then
    return finish(false, nil, 'BeamNG.Earth gave no roads for this stage: nothing written', M.NODATA)
  end
  local tm = M.wall()
  local m, why = M.match(j.stage, j.graph)
  j.matchS = M.wall() - tm
  if not m then return finish(false, nil, why or 'the stage could not be matched', M.FAILED) end
  -- the same thing one step later: roads arrived, but none of them near enough the organisers' line to be used
  if (m.gapM or 0) >= (m.lengthM or 0) - M.OUT_STEP_M then
    -- (noted, so the menu flags the stage Incomplete OSM data: events.noRoad. Not for the empty graph above, which is
    --  BeamNG.Earth's roads being off, not the map lacking them)
    if j.event and j.stage then
      pcall(events.saveNoRoad, j.event.id, j.stage.id, { mapKey = events.mapKey(j.stage.line), recceVersion = M.VERSION,
        lengthM = m.lengthM, gapM = m.gapM, date = os.date('!%Y-%m-%dT%H:%M:%SZ') })
    end
    return finish(false, nil, string.format(
      'no part of the stage ran on a road (%.0f m of %.0f m is gap): nothing written', m.gapM or 0, m.lengthM or 0),
      M.NODATA)
  end
  return write(j, m)
end

-- The road's ground along one edge (M.RAY_HEIGHTS): cands[i], every ground the rays hit at its i-th point (ds m
-- apart, ds from the ends too), za / zb the graph's heights at its two ends. Returns z[i] for the points whose ground
-- is the road's: the walk from each end keeps the ground nearest the last one kept, if it climbs RAY_GRADE or less
-- per metre since (over RAY_GAP_MAX points at most); kept by both walks, to RAY_AGREE_M.
function M.pickRays(cands, za, zb, ds)
  local n = #cands
  local function walk(from, to, dir, z0)
    local out, prev, gap = {}, z0, 1
    for i = from, to, dir do
      local best = nil
      for _, z in ipairs(cands[i] or {}) do
        if not best or abs(z - prev) < abs(best - prev) then best = z end
      end
      if best and abs(best - prev) <= M.RAY_GRADE * ds * math.min(gap, M.RAY_GAP_MAX) then
        out[i], prev, gap = best, best, 1
      else
        gap = gap + 1
      end
    end
    return out
  end
  local f, b = walk(1, n, 1, za), walk(n, 1, -1, zb)
  local z = {}
  for i = 1, n do
    if f[i] and b[i] and abs(f[i] - b[i]) <= M.RAY_AGREE_M then z[i] = f[i] end
  end
  return z
end

local function rayPrep(j)
  if not j.rayFrame then
    local line = j.stage.line
    j.rayFrame = M.frame(line[1][1], line[1][2])
    j.rayKml = {}
    for k, p in ipairs(line) do j.rayKml[k] = j.rayFrame.xy(p[1], p[2]) end
    j.rayGrid = M.NEAR_GRID and segGrid(j.rayKml, M.NEAR_CELL_M) or nil
  end
  j.graph.rays = j.graph.rays or {}
end

-- One edge's ground (e: { a, b } node names) into j.graph.rays, if it is near the stage; c: the counts so far
-- ({ kept, hits, near, rays }).
local function rayEdge(j, e, ray, c)
  local na, nb = j.graph.nodes[e[1]], j.graph.nodes[e[2]]
  if not (na and nb and na.lat and nb.lat and na.alt and nb.alt) then return end
  local fa, fb = j.rayFrame.xy(na.lat, na.lon), j.rayFrame.xy(nb.lat, nb.lon)
  local mid = { x = (fa.x + fb.x) / 2, y = (fa.y + fb.y) / 2 }
  if lineDist(j.rayGrid, mid, j.rayKml, M.CORRIDOR_M) > M.RAY_NEAR_M then return end
  c.near = c.near + 1
  local xa, ya, za = earth.toGame(na.lat, na.lon, na.alt)
  local xb, yb, zb = earth.toGame(nb.lat, nb.lon, nb.alt)
  if not (xa and xb) then return end
  za, zb = za or na.alt, zb or nb.alt
  local len = sqrt((xb - xa) ^ 2 + (yb - ya) ^ 2)
  local n = floor(len / M.RAY_STEP_M)
  if n < 2 then return end
  local cands, at = {}, {}
  for q = 1, n - 1 do
    local t = q / n
    local x, y, zg = xa + (xb - xa) * t, ya + (yb - ya) * t, za + (zb - za) * t
    local cq = {}
    for _, above in ipairs(M.RAY_ABOVE_M) do
      local top = zg + above
      local d = ray(vec3(x, y, top), vec3(0, 0, -1), M.RAY_DOWN_M)
      c.rays = c.rays + 1
      if d and d < M.RAY_DOWN_M then cq[#cq + 1] = top - d c.hits = c.hits + 1 end
    end
    cands[q], at[q] = cq, { x, y }
  end
  local z = M.pickRays(cands, za, zb, len / n)
  for q = 1, n - 1 do
    if z[q] then
      local lat, lon, alt = earth.toGeo(at[q][1], at[q][2], z[q])
      if lat then
        j.graph.rays[#j.graph.rays + 1] = { lat, lon, alt }
        c.kept = c.kept + 1
      end
    end
  end
end

local function rayFn()
  local ray = rawget(_G, 'castRayStatic')
  if M.RAY_HEIGHTS and ray and earth.toGame and earth.toGeo then return ray end
  return nil
end

-- The ground under edges (pairs: { a, b } node names), near the stage, while its cells are loaded round the car:
-- j.graph.rays, { lat, lon, alt } every RAY_STEP_M (see M.RAY_HEIGHTS). From the queue j.rayQueue (M.rayQueue), at
-- most `budget` rays this call (nil: all). Returns true when the queue is done. An edge that throws is logged and
-- left out; the rest go on.
function M.rayQueue(j, pairs)
  j.rayQueue = { pairs = pairs, at = 1, c = { kept = 0, hits = 0, near = 0, rays = 0 } }
  return j.rayQueue
end
function M.rayStep(j, budget)
  local q, ray = j.rayQueue, rayFn()
  if not q then return true end
  if not ray then q.at = #q.pairs + 1 return true end
  rayPrep(j)
  local start = q.c.rays
  while q.at <= #q.pairs and (not budget or q.c.rays - start < budget) do
    local ok, err = pcall(rayEdge, j, q.pairs[q.at], ray, q.c)
    if not ok then log('W', 'earthRally', 'auto recce: ground heights on one road: ' .. tostring(err)) end
    q.at = q.at + 1
  end
  return q.at > #q.pairs
end

-- All at once: how many points were kept, how many rays hit, how many edges were near the stage.
function M.sampleRays(j, pairs)
  local q = M.rayQueue(j, pairs)
  M.rayStep(j, nil)
  j.rayQueue = nil
  return q.c.kept, q.c.hits, q.c.near
end

-- One window's answer: its nodes into the accumulation as lat / lon, then the next window.
local function onWindow(myGen, token, i, r)
  -- (cancelled, superseded, or a second answer to a request already dealt with: a window asked for again after a
  --  rebase would otherwise be counted twice, and the plan would skip the one after it)
  if not job or myGen ~= gen or job.i ~= i or job.token ~= token then return end
  local j = job
  local w = j.plan[i]
  -- The origin may have moved while the window was being built, and then its x, y are in a frame that is gone and
  -- toGeo would read them in the new one. The window is thrown away and asked for again (it is named by lat / lon,
  -- so the same ground comes back), rather than converted with the wrong frame.
  local la, lo = earth.anchor()
  -- (a walk teleports, so the frame it answers in is never the one it was asked in: it says which frame its nodes
  --  are in (anchorLat / lon, current as it answers), or hands them over as lat / lon already (geoNodes))
  local wantLat, wantLon = j.askLat, j.askLon
  if type(r) == 'table' and r.anchorLat ~= nil then wantLat, wantLon = r.anchorLat, r.anchorLon end
  local geoAlready = type(r) == 'table' and type(r.geoNodes) == 'table'
  if not geoAlready and (earth.rebasing() or la ~= wantLat or lo ~= wantLon) then
    j.tries = (j.tries or 0) + 1
    if j.tries <= M.RETRIES then
      log('I', 'earthRally', 'auto recce: the world\'s origin moved under window ' .. i .. ': asking again')
      return M.ask(i)
    end
    return finish(false, nil, 'the world\'s origin kept moving while the roads were read', M.FAILED)
  end
  j.tries = 0
  if type(r) == 'table' and geoAlready and r.error == nil then
    r = { nodes = r.geoNodes, edges = r.edges, complete = r.complete, geo = true }
  end
  if type(r) ~= 'table' or r.error ~= nil or type(r.nodes) ~= 'table' then
    -- (1.7.3) Timed out, an exception, or rows that could not be read: asked again, ERROR_RETRIES times. After a
    -- timeout, TIMEOUT_RETRY_DELAY_S: the server is still building the window that timed out, on its one thread, so
    -- a quick re-ask would only queue behind it; after another error, RETRY_DELAY_S. Then the
    -- stage ends FAILED and says BeamNG.Earth did not answer. Before, the window was marked incomplete and the
    -- ending said the ground had "no map data on this computer", which sent the player off to drive ground that was
    -- already there. (A window that answers with cells missing is `complete = false` with no error: the branch
    -- below, as before.) (1.7.3) An error that asking again cannot change -- BeamNG.Earth's roads off, started
    -- without roads, no world yet, bad coordinates -- ends at once with its own reason.
    local what = type(r) == 'table' and tostring(r.error or 'no roads in the answer') or 'no answer'
    local why = M.windowErrorWhy(what)
    if why then
      log('W', 'earthRally', string.format('auto recce: window %d of %d: %s: not asked again', i, #j.plan, what))
      w.complete = false
      return finish(false, nil, why, M.FAILED, { windowError = what })
    end
    j.errTries = (j.errTries or 0) + 1
    if j.errTries <= M.ERROR_RETRIES then
      local wait = what == 'timed out' and M.TIMEOUT_RETRY_DELAY_S or M.RETRY_DELAY_S
      log('W', 'earthRally', string.format('auto recce: window %d of %d: %s: asking again in %g s (%d of %d)', i,
        #j.plan, what, wait, j.errTries, M.ERROR_RETRIES))
      -- (the token moved on now, so nothing answers into the wait; M.update asks again once it is over)
      j.token = (j.token or 0) + 1
      j.retryAt = M.wall() + wait
      return true
    end
    log('W', 'earthRally', string.format('auto recce: window %d of %d: %s, %d time(s): giving up', i, #j.plan, what,
      j.errTries))
    w.complete = false
    return finish(false, nil, string.format('BeamNG.Earth did not answer for this part of the stage (%s), so try ' ..
      'the auto recce again', what), M.FAILED, { noAnswer = what })
  else
    local added = 0
    for name, node in pairs(r.nodes) do
      -- (a node seen in an earlier window is the same node -- the names are stable across windows and across
      --  anchors -- so it is not converted or stored twice, and the overlap adds no geometry)
      if j.graph.nodes[name] == nil and r.geo then
        if type(node) == 'table' and node.lat ~= nil then
          j.graph.nodes[name] = { lat = node.lat, lon = node.lon, alt = node.alt, radius = node.radius }
          added = added + 1
        end
      elseif j.graph.nodes[name] == nil then
        local x, y, z, radius = nodePos(node)
        if x ~= nil then
          local lat, lon, alt = earth.toGeo(x, y, z or 0)
          if lat ~= nil then
            -- (radius is the road's half width: M.narrows reads it off the matched line for the "narrows" call, and the
            --  junctions keep it for their side roads, which the course tape is cut to (junctions.lua). The Python
            --  tool has no width at all, and writes 0, "not known")
            j.graph.nodes[name] = { lat = lat, lon = lon, alt = alt, radius = radius }
            added = added + 1
          end
        end
      end
    end
    local newPairs = {}
    for _, e in ipairs(r.edges or {}) do
      local a, b = edgeEnds(e)
      if a ~= nil and b ~= nil and a ~= b then
        local k = (a < b) and (a .. '|' .. b) or (b .. '|' .. a)
        if not j.seen[k] then
          j.seen[k] = true
          j.graph.edges[#j.graph.edges + 1] = { a, b }
          newPairs[#newPairs + 1] = { a, b }
        end
      end
    end
    -- (the ground under them, while it is loaded: RAY_BUDGET rays a frame, the next window asked for once they are
    --  all cast; a ray that fails is only a height not improved)
    w.complete = (r.complete ~= false)
    j.rayWin = { i = i, added = added }
    M.rayQueue(j, newPairs)
    if not M.rayStep(j, M.RAY_BUDGET) then
      j.rayWait = true
      return true
    end
  end
  return M.windowDone(j)
end

-- A window's rays all cast (or none to cast): logged, then the next window.
function M.windowDone(j)
  local rw, q = j.rayWin, j.rayQueue
  j.rayWin, j.rayQueue, j.rayWait = nil, nil, nil
  if rw then
    local i, w, c = rw.i, j.plan[rw.i], q and q.c
    if c and c.kept == 0 and c.near > 0 and rayFn() then
      log('I', 'earthRally', string.format('auto recce: window %d: no ground heights kept (%d ray hit(s) on %d road(s) ' ..
        'near the stage)', i, c.hits, c.near))
    end
    log('I', 'earthRally', string.format('auto recce: window %d of %d: %d new node(s)%s%s', i, #j.plan, rw.added,
      c and c.kept > 0 and string.format(', %d ground height(s)', c.kept) or '',
      w.complete and '' or ', incomplete (map cells not on this computer)'))
  end
  j.errTries = 0
  j.i = j.i + 1
  if j.i > #j.plan then return matchAndWrite(j) end
  return M.ask(j.i)
end

-- Ask BeamNG.Earth for window i.
function M.ask(i)
  local j = job
  if not j then return false end
  local w = j.plan[i]
  j.i = i
  j.askLat, j.askLon = earth.anchor()
  j.token = (j.token or 0) + 1
  local myGen, token = gen, j.token
  local ok, why = earth.roadGraph(w.lat, w.lon, { radius = j.radius, cachedOnly = true, home = (i == #j.plan) and not (M.noHome and M.noHome()) },
    function(r) onWindow(myGen, token, i, r) end)
  if not ok then return finish(false, nil, why or 'BeamNG.Earth refused the road graph request', M.FAILED) end
  return true
end

-- Start the auto recce of one stage. done(ok, matched, why, how) is called once, when the file has been written or
-- when it has been decided that none will be; `how` is the ending in figures (see finish). Returns false and why if
-- it cannot even start -- including when one is already running: it is one window at a time. (The menu refuses a
-- second one before it reaches here, so that the refusal cannot disturb the record of the one already going; this
-- is the guard for every other caller.)
--
-- The menu's button is wired to this through main.lua's uiAction ('autoRecce' / 'autoRecceStop'). It is also
-- callable on its own -- `require('earthRally/autoRecce').start(event, stage, print)` in the console runs one.
function M.start(event, stage, done)
  if job then return false, 'an auto recce is already running' end
  if not earth.hasRoadGraph() then
    return false, 'this BeamNG.Earth cannot hand out its road graph: drive the stage\'s recce instead'
  end
  if type(stage) ~= 'table' or type(stage.line) ~= 'table' or #stage.line < 2 then
    return false, 'the stage has no map line'
  end
  -- (where the world's origin is has to be known before a window's game coordinates can be converted at all, and
  --  it is what tells us the origin moved under one)
  if select(1, earth.anchor()) == nil then
    return false, 'BeamNG.Earth has not placed the world yet: wait until it is loaded'
  end
  local plan, why, radius, inner = M.plan(stage.line, (earth.roadGraphRadius and earth.roadGraphRadius()) or M.RADIUS_M)
  if not plan then return false, why end
  gen = gen + 1
  job = { event = event, stage = stage, plan = plan, radius = radius, inner = inner,
          graph = { nodes = {}, edges = {} }, seen = {}, i = 1, tries = 0, done = done, t0 = M.wall() }
  log('I', 'earthRally', string.format('auto recce: %s, %d window(s) of %.0f m%s', stage.id, #plan, radius,
    (earth.roadGraphMode and earth.roadGraphMode() == 'walk') and ', walking the car (official BeamNG.Earth)' or ''))
  return M.ask(1)
end

------------------------------------------------------------------------------------------
-- What this module assumes about BeamNG.Earth's api.roadGraph, which is not merged (and, as of today, not written:
-- the server-side helper `Server.road_graph_data` exists on the addon-api-road-graph branch as an uncommitted
-- working-tree change, but there is no api.lua wrapper, no capability name and no docs/ADDONS.md entry -- the draft
-- in docs/upstream-roadgraph.md says as much itself). Every one of these is read in exactly one place, named here,
-- so that correcting it is a small edit rather than a rewrite:
--
--   * `api.has('roadGraph')` is the capability name          -> earthAdapter.hasRoadGraph
--   * `api.roadGraph(lat, lon, opts, callback)`, one window per call, the callback given one table
--                                                            -> earthAdapter.roadGraph
--   * opts = { radius = m, cachedOnly = true }                -> M.ask
--   * the answer carries nodes, edges, complete, error        -> onWindow
--   * a node is [x, y, z, radius] or { x =, y =, z =, radius = }, in the current anchor frame
--                                                            -> nodePos
--   * an edge names its two nodes first                       -> edgeEnds
--   * node names are stable across windows and anchors        -> onWindow (the whole stitch rests on this; it is
--     the one assumption that is actually verified upstream -- navgraph.short_ids hashes the Overture id, so the
--     same node keeps the same name in every graph)
--   * the radius cap is 2000 m                                -> M.MAX_RADIUS_M
--
-- If the shape turns out different, the auto recce is unavailable rather than wrong: hasRoadGraph answers false for
-- a missing call or a renamed capability, and a window whose rows cannot be read adds no nodes, which leaves the
-- stage uncovered, which writes nothing.
return M
