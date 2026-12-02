-- earthRally/liveRecce: the auto recce run as the stage is driven, so a stage with no line (or a stale one: an
-- older auto recce's, events.matchedStale) is driven at once, with no recce first.
--
-- BeamNG.Earth keeps its AI road graph for the ground round the car (about 1100 m each way), and builds it again
-- every 400 m the car moves (its navgraph; roadWalk.lua reads the same graph after a teleport). Each new graph is
-- read here as it arrives: its nodes to lat / lon, added to the stage's own graph (node names are stable across
-- graphs, so the reads stitch), kept in the walk cache, and the ground under its roads sampled with rays while it
-- is loaded (autoRecce.rayQueue). The roads the walk cache already holds along the stage are read at the start, so
-- ground read before (an earlier run, a stage sharing roads) is matched before the car moves.
--
-- How far the stage is read is `reach`: the organisers' line from its start for as long as it stays EDGE_M inside a
-- read. Each time reach has grown by REMATCH_M, the stage cut at reach is matched with autoRecce.match (the same
-- matching, at the same constants, as the button's auto recce was), and the line the run drives on becomes that
-- match, then the organisers' line on from reach, flagged as having no road (so no notes are called on it, as on a
-- stretch with no road on the map). runner.lua swaps that in and gives the co-driver the notes it now has.
--
-- Once reach is the whole stage, the whole stage is matched once more and that line saved (events.saveMatched),
-- stamped with autoRecce.VERSION: the next run loads it straight away, and a stale line it replaces is gone. Never
-- a partial line: a run left before the end saves nothing.
--
-- Everything but M.update's reading of the game is pure and tested offline (tests/test_liverecce.lua).
local ar = require('earthRally/autoRecce')
local events = require('earthRally/events')

local M = {}

local abs, sqrt, floor = math.abs, math.sqrt, math.floor

M.EDGE_M = 150             -- the organisers' line counts as read up to this far inside a read's edge: the roads
                           -- the match may route along lie round the line, and a road cut off at the read's edge
                           -- must not be taken for a dead end (autoRecce's CORRIDOR_M, 300, for a whole stage; the
                           -- stretch nearest a read's edge is matched again when the next read comes in)
M.KEEP_MARGIN_M = 25       -- a read's extent taken in by this on every side (roadWalk.KEEP_MARGIN_M)
M.REMATCH_M = 150          -- matched again once reach has grown this far (a graph comes every 400 m driven)
M.END_SLACK_M = 250        -- the stage's last this many metres count as read once inside a read (M.reach)
M.CACHE_RADIUS_M = 300     -- the walk cache read along the stage in windows of this half size (one kept read must
M.CACHE_STEP_M = 200       -- hold a whole window), centred every this far along the organisers' line
M.CACHE_MARGIN_M = 200
M.MIN_NODES = 2            -- a read with fewer nodes than this says nothing about where it reaches
-- The ground a read covers for certain round the car as it comes in, where its roads do not show it (a stage that
-- starts at the end of a road): BeamNG.Earth's graph is GRAPH_M each way round the point it was built at, built
-- again every REBUILD_M the car moves, and the car may have moved on a little before it arrives.
M.GRAPH_M = 1100
M.REBUILD_M = 400
M.CAR_HALF_M = M.GRAPH_M - M.REBUILD_M - 200   -- (200: the car's way on while the graph is built and sent)
M.CAR_IN_READ_M = 300      -- ... counted only when the car is inside the read's roads, or this near them

------------------------------------------------------------------------------------------ pure

-- A new live recce of `stage` (its `line`: the organisers' { { lat, lon }... }). nil and why when it cannot be.
function M.new(event, stage)
  if type(stage) ~= 'table' or type(stage.line) ~= 'table' or #stage.line < 2 then return nil, 'the stage has no map line' end
  local line = stage.line
  local fr = ar.frame(line[1][1], line[1][2])
  local kml = {}
  for i, p in ipairs(line) do kml[i] = fr.xy(p[1], p[2]) end
  local walk, walkAlong = ar.resample(kml, ar.COVER_SAMPLE_M)
  local lr = {
    event = event, stage = stage, fr = fr, kml = kml, walk = walk, walkAlong = walkAlong,
    total = walkAlong[#walkAlong] or 0,
    graph = { nodes = {}, edges = {} }, seen = {}, rects = {},
    reachM = 0, matchedM = nil, version = 0, reads = 0,
  }
  lr.source = M.stitch(lr, nil)
  return lr
end

-- The ground a read covers for certain, in the stage's frame: { x0, y0, x1, y1 }, taken in by KEEP_MARGIN_M.
-- BeamNG.Earth's graph is a square GRAPH_M each way round the point it was built at, and that point is no more than
-- REBUILD_M (and a little) from the car as the graph comes in (car: the car's place then, in the stage's frame).
-- Every node lies inside the square, so its centre is held both ways: the ground covered for certain reaches out to
-- the farthest node and to GRAPH_M less that distance round the car, whichever is the farther. Without the car, the
-- nodes' own box. nil when there is nothing to tell by.
function M.rectFor(lr, nodes, car)
  local x0, y0, x1, y1, n = math.huge, math.huge, -math.huge, -math.huge, 0
  for _, nd in pairs(nodes or {}) do
    if type(nd) == 'table' and nd.lat and nd.lon then
      local p = lr.fr.xy(nd.lat, nd.lon)
      if p.x < x0 then x0 = p.x end
      if p.x > x1 then x1 = p.x end
      if p.y < y0 then y0 = p.y end
      if p.y > y1 then y1 = p.y end
      n = n + 1
    end
  end
  -- (the car's square only for a read whose roads are round the car: a graph still from where the car was before a
  --  teleport, in the same world frame, must not be taken for the ground round where it is now)
  if car and n >= M.MIN_NODES and (car.x < x0 - M.CAR_IN_READ_M or car.x > x1 + M.CAR_IN_READ_M or
     car.y < y0 - M.CAR_IN_READ_M or car.y > y1 + M.CAR_IN_READ_M) then
    car = nil
  end
  if car then
    local h = M.CAR_HALF_M
    x0, y0 = math.min(x0, car.x - h), math.min(y0, car.y - h)
    x1, y1 = math.max(x1, car.x + h), math.max(y1, car.y + h)
  elseif n < M.MIN_NODES then
    return nil
  end
  local k = M.KEEP_MARGIN_M
  if x1 - x0 <= 2 * k or y1 - y0 <= 2 * k then return nil end
  return { x0 + k, y0 + k, x1 - k, y1 - k }
end

-- One read into the stage's graph: nodes { [name] = { lat, lon, alt, radius } }, edges { { a, b }... }, and the
-- ground it covered (rect: M.rectFor's, or nil for none). Returns the edges new to the graph (for the rays).
function M.addRead(lr, nodes, edges, rect)
  for name, nd in pairs(nodes or {}) do
    if lr.graph.nodes[name] == nil and type(nd) == 'table' and nd.lat ~= nil then
      lr.graph.nodes[name] = { lat = nd.lat, lon = nd.lon, alt = nd.alt, radius = nd.radius }
      lr.nodeCount = (lr.nodeCount or 0) + 1
    end
  end
  local fresh = {}
  for _, e in ipairs(edges or {}) do
    local a, b = e[1], e[2]
    if a ~= nil and b ~= nil and a ~= b then
      local k = (tostring(a) < tostring(b)) and (a .. '|' .. b) or (b .. '|' .. a)
      if not lr.seen[k] then
        lr.seen[k] = true
        lr.graph.edges[#lr.graph.edges + 1] = { a, b }
        fresh[#fresh + 1] = { a, b }
      end
    end
  end
  if rect then lr.rects[#lr.rects + 1] = rect end
  lr.reads = lr.reads + 1
  return fresh
end

-- How far along the organisers' line (m) it has been read without a break from its start: each sample point of it
-- EDGE_M or more inside some read.
function M.reach(lr)
  local out = 0
  for k, p in ipairs(lr.walk) do
    -- (the stage's last END_SLACK_M only inside a read, not EDGE_M in: the roads round the line matter less there
    --  than a line saved while the car is still at the finish. Still read, every metre of it)
    local e = (lr.walkAlong[k] >= lr.total - M.END_SLACK_M) and 0 or M.EDGE_M
    local ok = false
    for _, r in ipairs(lr.rects) do
      if p.x >= r[1] + e and p.x <= r[3] - e and p.y >= r[2] + e and p.y <= r[4] - e then ok = true break end
    end
    if not ok then return out end
    out = lr.walkAlong[k]
  end
  return out
end

-- The organisers' line from its start to s m along it ({ { lat, lon }... }, the last point where s falls).
function M.cut(lr, s)
  local line, kml = lr.stage.line, lr.kml
  local out, acc = { { line[1][1], line[1][2] } }, 0
  for i = 2, #kml do
    local d = sqrt((kml[i].x - kml[i - 1].x) ^ 2 + (kml[i].y - kml[i - 1].y) ^ 2)
    if acc + d >= s then
      local t = d > 0 and (s - acc) / d or 0
      local x, y = kml[i - 1].x + (kml[i].x - kml[i - 1].x) * t, kml[i - 1].y + (kml[i].y - kml[i - 1].y) * t
      local la, lo = lr.fr.latlon(x, y)
      if t > 0 then out[#out + 1] = { la, lo } end
      return out
    end
    acc = acc + d
    out[#out + 1] = { line[i][1], line[i][2] }
  end
  return out
end

-- The line the run drives on now: the match `m` of the stage up to reach (nil: none yet), then the organisers' line
-- from reach on, every autoRecce.OUT_STEP_M, flagged as having no road and not read yet ({ lat, lon, alt, 1, 1 }: no
-- notes there, and no flag on the HUD for it: it is not road missing from the map). Its
-- height is the last matched point's (nil: lr.baseAlt, else 0): no note is called on it, and it is replaced as the
-- recce reads on. The table carries the match's junctions, narrows and controls for the run (events.setLive), and
-- the whole stage's mapKey, so they are read for this stage.
function M.stitch(lr, m)
  local pts = {}
  for i, p in ipairs(m and m.points or {}) do pts[i] = p end
  local from = m and lr.matchedM or 0
  local alt = (#pts > 0 and pts[#pts][3]) or lr.baseAlt or 0
  local tail = {}
  do
    local kml, acc = lr.kml, 0
    local seg = {}
    for i = 1, #kml do
      if i > 1 then acc = acc + sqrt((kml[i].x - kml[i - 1].x) ^ 2 + (kml[i].y - kml[i - 1].y) ^ 2) end
      if acc > from then seg[#seg + 1] = kml[i] end
    end
    if #seg > 0 then
      -- (from the point at reach itself, so the tail starts where the match ended on the organisers' line)
      local c = M.cut(lr, from)
      local q = c[#c]
      table.insert(seg, 1, lr.fr.xy(q[1], q[2]))
      local rs = (#seg >= 2) and ar.resample(seg, ar.OUT_STEP_M) or seg
      for k, p in ipairs(rs) do
        if not (k == 1 and #pts > 0) then
          local la, lo = lr.fr.latlon(p.x, p.y)
          tail[#tail + 1] = { la, lo, alt, 1, 1 }    -- (5th: not read yet, runner.lua's unread)
        end
      end
    end
  end
  for _, p in ipairs(tail) do pts[#pts + 1] = p end
  return {
    points = pts, live = true, reachM = from, total = lr.total,
    junctions = m and m.junctions or {}, narrows = m and m.narrows or {}, bridges = m and m.bridges or {},
    controls = m and m.controls or nil, format = 2,
    mapKey = events.mapKey(lr.stage.line),
  }
end

-- Match again if reach has grown enough. Returns true when lr.source is new (the run should take it), and sets
-- lr.final (the whole stage, matched) once reach is the whole stage.
function M.rematch(lr, force)
  if lr.final then return false end
  if next(lr.graph.nodes) == nil then return false end
  local reach = M.reach(lr)
  lr.reachM = reach
  local whole = reach >= lr.total - ar.COVER_SAMPLE_M
  -- (the whole stage matched already with no road anywhere: again only once more roads have come in)
  if whole and lr.wholeAt == lr.nodeCount and not force then return false end
  if not whole then
    if reach <= 0 then return false end
    if not force and lr.matchedM and reach - lr.matchedM < M.REMATCH_M then return false end
  end
  local stage = lr.stage
  local sub = stage
  if not whole then
    -- (the stop control is past the finish: not on a stage cut short)
    sub = { id = stage.id, line = M.cut(lr, reach), controls = { atc = (stage.controls or {}).atc } }
    if #sub.line < 2 then return false end
  end
  local t0 = os.clock()
  local ok, m, why = pcall(ar.match, sub, lr.graph)
  lr.matchMs = (os.clock() - t0) * 1000
  if not ok or not m then
    log('W', 'earthRally', 'live recce: the stage could not be matched: ' .. tostring(ok and why or m))
    return false
  end
  lr.matchedM = whole and lr.total or reach
  if whole then lr.wholeAt = lr.nodeCount end
  lr.version = lr.version + 1
  if whole then
    -- (as autoRecce's own ending: a line with no road anywhere is not kept)
    if (m.gapM or 0) < (m.lengthM or 0) - ar.OUT_STEP_M then lr.final = m
    else lr.noRoad = { lengthM = m.lengthM, gapM = m.gapM } end     -- (M.saveNoRoad: the menu flags the stage)
    lr.source = lr.final and m or M.stitch(lr, m)
    if lr.final then lr.source.live = true end
  else
    lr.source = M.stitch(lr, m)
  end
  return true
end

-- The start's height known (lr.baseAlt): the line before any match given it.
function M.setBaseAlt(lr, alt)
  lr.baseAlt = alt
  if lr.version == 0 then lr.source = M.stitch(lr, nil) end
end

-- Save the whole line, once (and only a whole one). Returns true when saved now.
function M.save(lr)
  if not lr.final or lr.saved then return false end
  local m = {}
  for k, v in pairs(lr.final) do if k ~= 'live' then m[k] = v end end
  m.source = "BeamNG.Earth's roads (the live recce)"
  local ok, err = pcall(events.saveMatched, lr.event.id, lr.stage.id, m)
  if not ok then
    log('E', 'earthRally', 'live recce: the line could not be saved: ' .. tostring(err))
    lr.saved = 'failed'
    return false
  end
  lr.saved = true
  log('I', 'earthRally', string.format('live recce: %s saved, %.1f km, %.0f m with no road, version %d',
    tostring(lr.stage.id), (m.lengthM or 0) / 1000, m.gapM or 0, ar.VERSION))
  return true
end

-- The whole stage read and no road found to match it to (lr.noRoad): noted once, so the menu can flag the stage
-- (events.noRoad: Incomplete OSM data). Never once a line is kept (it clears the note). Returns true when noted now.
function M.saveNoRoad(lr)
  if not lr.noRoad or lr.final or lr.noRoadSaved then return false end
  local ok, err = pcall(events.saveNoRoad, lr.event.id, lr.stage.id, { mapKey = events.mapKey(lr.stage.line),
    recceVersion = ar.VERSION, lengthM = lr.noRoad.lengthM, gapM = lr.noRoad.gapM,
    date = os.date('!%Y-%m-%dT%H:%M:%SZ') })
  if not ok then log('E', 'earthRally', 'live recce: the no-road note could not be saved: ' .. tostring(err)) return false end
  lr.noRoadSaved = true
  log('I', 'earthRally', 'live recce: ' .. tostring(lr.stage.id) .. ' has no road on the map anywhere: noted')
  return true
end

------------------------------------------------------------------------------------------ the game

local function api() return rawget(_G, 'beamngEarth_api') end
local function core() return rawget(_G, 'beamngEarth_core') end
local function navgraph()
  local ok, n = pcall(require, 'beamngEarth/navgraph')
  if ok and type(n) == 'table' and type(n.currentGraph) == 'function' then return n end
  return nil
end
M._navgraph = navgraph

-- Can this BeamNG.Earth hand out the road graph round the car (and place its nodes)?
function M.available()
  local a, c = api(), core()
  return a ~= nil and type(a.toGeo) == 'function' and type(c) == 'table' and type(c._state) == 'function'
     and navgraph() ~= nil
end

local function settled()
  local a = api()
  local ok, r = pcall(a.ready)
  if not (ok and r) then return false end
  if type(a.rebasing) == 'function' then
    local okR, rb = pcall(a.rebasing)
    if okR and rb then return false end
  end
  return true
end

-- The roads the walk cache holds along the stage, read in at the start.
function M.readCache(lr)
  local okC, cache = pcall(require, 'earthRally/walkCache')
  if not okC then return 0 end
  local plan = {}
  for _, q in ipairs((ar.resample(lr.kml, M.CACHE_STEP_M))) do
    local la, lo = lr.fr.latlon(q.x, q.y)
    plan[#plan + 1] = { lat = la, lon = lo, x = q.x, y = q.y }
  end
  local n = 0
  for _, w in ipairs(plan) do
    local okV, hit = pcall(cache.covered, w.lat, w.lon, M.CACHE_RADIUS_M)
    if okV and hit then
      local okR, r = pcall(cache.read, w.lat, w.lon, M.CACHE_RADIUS_M, M.CACHE_MARGIN_M)
      if okR and type(r) == 'table' then
        local h = M.CACHE_RADIUS_M - M.KEEP_MARGIN_M
        local fresh = M.addRead(lr, r.geoNodes, r.edges, { w.x - h, w.y - h, w.x + h, w.y + h })
        lr.pendingRays = lr.pendingRays or {}
        for _, e in ipairs(fresh) do lr.pendingRays[#lr.pendingRays + 1] = e end
        n = n + 1
      end
    end
  end
  if n > 0 then log('I', 'earthRally', string.format('live recce: %d window(s) of the stage read from the cache', n)) end
  return n
end

-- One new road graph round the car, if one has come: read into the stage. true when it was.
local function readGraph(lr)
  local n = navgraph()
  if not n or not settled() then return false end
  local okG, g = pcall(n.currentGraph)
  if not (okG and type(g) == 'table' and type(g.nodes) == 'table' and type(g.edges) == 'table') then return false end
  if g.serial == lr.serial and g.anchor == lr.anchor then return false end
  local c = core()
  local okS, st = pcall(function() return c._state() end)
  local aid = okS and type(st) == 'table' and st.anchorId or nil
  if not (aid and g.anchor == aid) then return false end      -- (a graph from before the origin moved: wait)
  lr.serial, lr.anchor = g.serial, g.anchor
  local a = api()
  local geoNodes = {}
  for name, nd in pairs(g.nodes) do
    local x, y, z, rad
    if type(nd) == 'table' then x, y, z, rad = nd[1] or nd.x, nd[2] or nd.y, nd[3] or nd.z, nd[4] or nd.radius end
    if x then
      local ok, la, lo, al = pcall(a.toGeo, x, y, z or 0)
      if ok and la then geoNodes[name] = { lat = la, lon = lo, alt = al, radius = rad } end
    end
  end
  local edges = {}
  for _, e in ipairs(g.edges) do
    if type(e) == 'table' then
      local ea, eb = e[1], e[2]
      if e.inNode ~= nil then ea, eb = e.inNode, e.outNode end
      edges[#edges + 1] = { ea, eb }
    end
  end
  local okP, p = pcall(a.pose)
  local carXY = (okP and type(p) == 'table' and p.lat and p.lon) and lr.fr.xy(p.lat, p.lon) or nil
  local rect = M.rectFor(lr, geoNodes, carXY)
  local fresh = M.addRead(lr, geoNodes, edges, rect)
  lr.pendingRays = lr.pendingRays or {}
  for _, e in ipairs(fresh) do lr.pendingRays[#lr.pendingRays + 1] = e end
  -- (kept for next time, as a walk's read is: the square inside the box, round its middle)
  if rect then
    local cx, cy = (rect[1] + rect[3]) / 2, (rect[2] + rect[4]) / 2
    local half = math.min(rect[3] - rect[1], rect[4] - rect[2]) / 2 - M.KEEP_MARGIN_M
    local la, lo = lr.fr.latlon(cx, cy)
    local okC, cache = pcall(require, 'earthRally/walkCache')
    if okC then pcall(cache.store, geoNodes, edges, la, lo, half) end
  end
  log('I', 'earthRally', string.format('live recce: road graph %s read, %d new road(s), the stage read to %.0f m of %.0f m',
    tostring(g.serial), #fresh, M.reach(lr), lr.total))
  return true
end

-- A BeamNG.Earth that hands out the road graph anywhere (the fork's api.roadGraph: earthAdapter.roadGraphMode 'api')
-- has the whole stage matched at once, with the car left where it is, by the auto recce's own job (autoRecce.start),
-- which writes the file itself, stamped. The road graph round the car goes on being read meanwhile, and the first to
-- have the whole stage wins.
function M.startWhole(lr)
  local okE, earth = pcall(require, 'earthRally/earthAdapter')
  if not okE or lr.wholeJob ~= nil then return false end
  if not (earth.roadGraphMode and earth.roadGraphMode() == 'api') or ar.busy() then lr.wholeJob = false return false end
  local ok, why = ar.start(lr.event, lr.stage, function(done, m)
    lr.wholeJob = 'done'
    if done and m and not lr.final then
      lr.final, lr.saved = m, true          -- (autoRecce wrote it)
      lr.matchedM, lr.version = lr.total, lr.version + 1
      lr.source = m
      lr.source.live = true
      log('I', 'earthRally', 'live recce: the whole stage matched from BeamNG.Earth\'s road graph at once')
    end
  end)
  lr.wholeJob = ok and 'running' or false
  if ok then ar.markRun() end          -- (the run's own: not an auto recce the menu shows, guards or stops)
  if not ok then log('I', 'earthRally', 'live recce: no whole-stage match at once (' .. tostring(why) .. ')') end
  return ok
end

-- The run over: a whole-stage job still going stopped.
function M.stop(lr)
  if lr and lr.wholeJob == 'running' and ar.busy() then pcall(ar.cancel, true) end
end

-- Every frame of a run that is recced live. Returns true when lr.source is new.
function M.update(lr)
  if not lr or lr.final then return false end
  if lr.wholeJob == nil then pcall(M.startWhole, lr) end
  -- (the ground under the new roads first, RAY_BUDGET rays a frame, then the match)
  if lr.rayWait then
    if not settled() then return false end       -- (no rays, no toGame / toGeo, while the origin moves)
    if not ar.rayStep(lr, ar.RAY_BUDGET) then return false end
    lr.rayWait, lr.rayQueue = nil, nil
    return M.rematch(lr)
  end
  local okR, got = pcall(readGraph, lr)
  if not okR then log('W', 'earthRally', 'live recce: the road graph could not be read: ' .. tostring(got)) end
  if lr.pendingRays and #lr.pendingRays > 0 then
    ar.rayQueue(lr, lr.pendingRays)
    lr.pendingRays = nil
    lr.rayWait = true
    return false
  end
  if okR and got then return M.rematch(lr) end
  return false
end

return M
