-- earthRally/walkCache: the roads the walk has read, kept on disk, so ground read once is never walked again.
--
-- roadWalk reads BeamNG.Earth's traffic road map round the car at each stop. Each read is kept here in lat / lon:
-- its nodes and edges, and the square of ground it covered. A later window whose whole square lies inside squares
-- already read is answered from here, with no teleport. That covers a rally's second and third loops, a Reset and
-- a new auto recce, and stages that share roads.
--
-- Kept honest: everything is stamped with the BeamNG.Earth version that built it, and a tile written by another
-- version is thrown away whole (its roads may have changed); a square older than MAX_AGE_DAYS is not trusted.
--
-- Files: DIR .. '<tileLat>_<tileLon>.json', one per TILE_DEG square:
--   { v = 1, earth = '<version>', squares = { { lat, lon, half, t } ... },
--     nodes = { [name] = { lat, lon, alt, radius } }, edges = { { a, b } ... } }
-- A node or edge lives in the tile of its (first) node. A square in the tile of its centre.
local M = {}

M.DIR = '/earthRally/roadcache/'
M.TILE_DEG = 0.1
M.MAX_AGE_DAYS = 30
M.NEAR_CAR_M = 400       -- a read is kept only with a road this near the car
M.SAMPLE_M = 50          -- a window's square is checked for coverage at a point every this far
M.EDGE_REACH_M = 1500    -- read looks for edges this much further out than its nodes: an edge is filed under its
                         -- first node, which can be outside the reach while the other is inside (D38)

local tiles = {}         -- key -> tile table (loaded or new)
local dirty = {}

local function api() return rawget(_G, 'beamngEarth_api') end

-- BeamNG.Earth's own version, or its API version where that is all it says; nil: nothing is kept.
function M.stamp()
  local a = api()
  if not a then return nil end
  if type(a.earthVersion) == 'function' then
    local ok, v = pcall(a.earthVersion)
    if ok and v ~= nil then return tostring(v) end
  end
  return nil      -- (not known yet, before the server's hello: nothing kept or trusted, rather than a wrong stamp)
end

local floor, cos, pi = math.floor, math.cos, math.pi
local function tileOf(lat, lon) return floor(lat / M.TILE_DEG), floor(lon / M.TILE_DEG) end
local function key(ti, tj) return ti .. '_' .. tj end
local function mLat() return 111320 end
local function mLon(lat) return 111320 * cos(lat * pi / 180) end

local function now() return os.time() end
local function edgeId(a, b)
  a, b = tostring(a), tostring(b)
  if a < b then return a .. '|' .. b end
  return b .. '|' .. a
end
M._now = now

local function load(ti, tj, stamp)
  local k = key(ti, tj)
  local t = tiles[k]
  if t == nil then
    local path = M.DIR .. k .. '.json'
    local ok, r = false, nil
    if FS and FS:fileExists(path) then ok, r = pcall(jsonReadFile, path) end
    t = (ok and type(r) == 'table' and r.v == 1) and r or false
    tiles[k] = t
  end
  if t and t.earth ~= stamp then t = false end          -- (another BeamNG.Earth's roads: not trusted, replaced)
  return t or nil
end

local function tileFor(lat, lon, stamp)
  local ti, tj = tileOf(lat, lon)
  local t = load(ti, tj, stamp)
  if not t then
    t = { v = 1, earth = stamp, squares = {}, nodes = {}, edges = {} }
    tiles[key(ti, tj)] = t
  end
  return t, key(ti, tj)
end

-- Keep one read: geo nodes { [name] = { lat, lon, alt, radius } }, edges { { a, b } ... }, the square it covered
-- (centre lat, lon, half size m). Written to disk at once.
function M.store(nodes, edges, cLat, cLon, half)
  local stamp = M.stamp()
  if not stamp or type(nodes) ~= 'table' then return false end
  -- (a read that does not look like the ground round the car is not kept: no roads at all, or none near the car --
  --  a graph built for somewhere else, landing just after the teleport. Kept, it would be trusted for 30 days)
  local kl0, ko0, near = mLat(), mLon(cLat), false
  for _, n in pairs(nodes) do
    if type(n) == 'table' and n.lat and math.abs((n.lat - cLat) * kl0) <= M.NEAR_CAR_M
       and math.abs((n.lon - cLon) * ko0) <= M.NEAR_CAR_M then near = true break end
  end
  if not near then return false end
  local t, k = tileFor(cLat, cLon, stamp)
  -- what was kept inside this square before and is not in this read goes: this read is the map as it is now (a
  -- road removed or moved since is not kept beside the new one). An old edge goes when one of its nodes went, or
  -- when this read has both its nodes and not the edge. An edge with one node outside this read stays: the read
  -- cannot have it (BeamNG.Earth's graph keeps only edges with both ends inside), so it is not evidence it is gone.
  local kl, ko = mLat(), mLon(cLat)
  local newEdge = {}
  for _, e in ipairs(edges or {}) do if e[1] ~= nil and e[2] ~= nil then newEdge[edgeId(e[1], e[2])] = true end end
  local over = M._tilesOver(cLat, cLon, half + 200, stamp)
  local gone, goneIn = {}, {}      -- (across all the tiles first: an edge lives in its first node's tile)
  for ti, ot in ipairs(over) do
    for name, n in pairs(ot.nodes or {}) do
      if nodes[name] == nil and math.abs((n[1] - cLat) * kl) <= half and math.abs((n[2] - cLon) * ko) <= half then
        ot.nodes[name] = nil
        gone[name], goneIn[ti] = true, true
      end
    end
  end
  for ti, ot in ipairs(over) do
    local keep, changed = {}, false
    for _, e in ipairs(ot.edges or {}) do
      local a, b = e[1], e[2]
      local drop = gone[a] or gone[b] or (nodes[a] ~= nil and nodes[b] ~= nil and not newEdge[edgeId(a, b)])
      if drop then changed = true else keep[#keep + 1] = e end
    end
    if changed then ot.edges, ot.seen = keep, nil end
    if changed or goneIn[ti] then
      for kk, tt in pairs(tiles) do if tt == ot then dirty[kk] = true end end
    end
  end
  t.squares[#t.squares + 1] = { cLat, cLon, half, now() }
  dirty[k] = true
  for name, n in pairs(nodes) do
    if type(n) == 'table' and n.lat then
      local nt, nk = tileFor(n.lat, n.lon, stamp)
      nt.nodes[name] = { n.lat, n.lon, n.alt or 0, n.radius or 0 }
      dirty[nk] = true
      -- (D38) a node that moved across a tile line: its copy in the old tile goes
      for _, ot in ipairs(over) do
        if ot ~= nt and ot.nodes and ot.nodes[name] ~= nil then
          ot.nodes[name] = nil
          for kk, tt in pairs(tiles) do if tt == ot then dirty[kk] = true end end
        end
      end
    end
  end
  for _, e in ipairs(edges or {}) do
    local a, b = e[1], e[2]
    local n = a and nodes[a]
    if n and b ~= nil and a ~= b then
      local et, ek = tileFor(n.lat, n.lon, stamp)
      if not et.seen then              -- (the tile's edges by id, built once: no scan per edge)
        et.seen = {}
        for _, x in ipairs(et.edges) do et.seen[edgeId(x[1], x[2])] = true end
      end
      local id = edgeId(a, b)
      if not et.seen[id] then
        et.edges[#et.edges + 1] = { a, b }
        et.seen[id] = true
      end
    end
  end
  M.flush()
  return true
end

local madeDir = false
function M.flush()
  if not jsonWriteFile then dirty = {} return end
  if not madeDir and FS and FS.directoryCreate then pcall(FS.directoryCreate, FS, M.DIR, true) madeDir = true end
  for k in pairs(dirty) do
    local t = tiles[k]
    if t then
      local out = { v = 1, earth = t.earth, squares = t.squares, nodes = t.nodes, edges = t.edges }
      pcall(jsonWriteFile, M.DIR .. k .. '.json', out, false)
    end
  end
  dirty = {}
end

-- The tiles a square touches.
local function tilesOver(lat, lon, half, stamp)
  local dLat, dLon = half / mLat(), half / mLon(lat)
  local i0, j0 = tileOf(lat - dLat, lon - dLon)
  local i1, j1 = tileOf(lat + dLat, lon + dLon)
  local out = {}
  for i = i0, i1 do for j = j0, j1 do
    local t = load(i, j, stamp)
    if t then out[#out + 1] = t end
  end end
  return out
end

-- Has the whole square (centre lat, lon, half size m) been read, by this BeamNG.Earth, within MAX_AGE_DAYS?
function M.covered(lat, lon, half)
  local stamp = M.stamp()
  if not stamp then return false end
  local oldest = now() - M.MAX_AGE_DAYS * 86400
  -- the squares that could cover any of it: those in the tiles round it, reach included (a square's centre can be
  -- in the next tile over)
  local sq = {}
  for _, t in ipairs(tilesOver(lat, lon, half + 1200, stamp)) do
    for _, s in ipairs(t.squares or {}) do
      if (s[4] or 0) >= oldest then sq[#sq + 1] = s end
    end
  end
  -- One stored square must hold the whole window. Squares stitched together are not enough: BeamNG.Earth's graph
  -- keeps only the edges with both ends inside it, so a road crossing the seam between two reads is in neither.
  local kl = mLat()
  for _, s in ipairs(sq) do
    local ko = mLon(s[1])
    if math.abs((lat - s[1]) * kl) + half <= s[3] and math.abs((lon - s[2]) * ko) + half <= s[3] then return true end
  end
  return false
end

-- The roads kept for a square: { geoNodes = { [name] = { lat, lon, alt, radius } }, edges = { { a, b } ... } }.
-- Nodes within the square plus `margin` m; the edges with a node among them.
function M.read(lat, lon, half, margin)
  local stamp = M.stamp()
  local reach = half + (margin or 0)
  local kl, ko = mLat(), mLon(lat)
  local nodes, edges = {}, {}
  local ts = tilesOver(lat, lon, reach, stamp)
  for _, t in ipairs(ts) do
    for name, n in pairs(t.nodes or {}) do
      if math.abs((n[1] - lat) * kl) <= reach and math.abs((n[2] - lon) * ko) <= reach then
        nodes[name] = { lat = n[1], lon = n[2], alt = n[3], radius = n[4] }
      end
    end
  end
  -- (D38) edges from further out too, each once: one filed under a node outside the reach, or kept in two tiles
  local seen = {}
  for _, t in ipairs(tilesOver(lat, lon, reach + M.EDGE_REACH_M, stamp)) do
    for _, e in ipairs(t.edges or {}) do
      if nodes[e[1]] or nodes[e[2]] then
        local id = edgeId(e[1], e[2])
        if not seen[id] then
          seen[id] = true
          edges[#edges + 1] = { e[1], e[2] }
        end
      end
    end
  end
  return { geoNodes = nodes, edges = edges, complete = true }
end

M._tilesOver = tilesOver
-- Everything forgotten from memory (a test; or after the files were removed).
function M.forget() tiles, dirty = {}, {} end
return M
