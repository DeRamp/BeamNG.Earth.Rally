-- earthRally/surface: what a stage is driven on -- tarmac, gravel, dirt or snow -- for the line under its name on the
-- stage page and the row in a rally's stage list (docs/mockups-ui-revamp/plan.html).
--
-- Two sources, the first that has an answer wins, and with neither the menu shows no surface at all (never a guess):
--   1. the organiser: a Surface line in the stage's block of rally.txt or in stage.txt ("Surface: gravel", or
--      "Surface: gravel, tarmac 0-1.2 km"), or "surface" on the stage's itinerary row of an event file
--   2. your drives: what the car's tyres were on (runner.lua samples the ground under the wheels as you drive the
--      stage), kept per stage in /earthRally/surface/ and replaced by each new drive that reached the finish
--
-- A surface is a list of parts along the stage, { { kind, from, to }... } with from and to fractions of the stage
-- (0 at the start control, 1 at the flying finish), in order, covering it. The menu writes the words from it (the
-- main surface, and any other that is more than a tenth of the stage, with where), in the player's units.
local M = {}

M.KINDS = { 'tarmac', 'gravel', 'dirt', 'snow' }
local IS_KIND = { tarmac = true, gravel = true, dirt = true, snow = true }

-- the words an organiser might write, folded to our four
local WORDS = {
  tarmac = 'tarmac', asphalt = 'tarmac', asphault = 'tarmac', paved = 'tarmac', pavement = 'tarmac', concrete = 'tarmac',
  bitumen = 'tarmac', sealed = 'tarmac', blacktop = 'tarmac',
  gravel = 'gravel', loose = 'gravel', unpaved = 'gravel', unsealed = 'gravel', rock = 'gravel', rocky = 'gravel',
  dirt = 'dirt', mud = 'dirt', sand = 'dirt', earth = 'dirt', grass = 'dirt', forest = 'dirt',
  snow = 'snow', ice = 'snow', icy = 'snow', snowy = 'snow',
}

-- The game's ground models (the names its materials carry, art/groundmodels) folded to our four; anything else
-- (a kerb, metal, wood, an unknown name) says nothing about the stage and is not counted.
-- UNVERIFIED IN GAME: which ground models BeamNG.Earth gives its roads. The names here are the game's own; if a
-- drive on a known gravel road reads as something else, the name is added here and nowhere else.
local GROUND = {
  ASPHALT = 'tarmac', ASPHALT_WET = 'tarmac', ASPHALT_OLD = 'tarmac', ASPHALT_PREPPED = 'tarmac', CONCRETE = 'tarmac',
  COBBLESTONE = 'tarmac', SLIPPERY = 'tarmac', RUMBLE_STRIP = 'tarmac',
  GRAVEL = 'gravel', ROCK = 'gravel', GRAVEL_WET = 'gravel',
  DIRT = 'dirt', DIRT_DUSTY = 'dirt', DIRT_DUSTY_LOOSE = 'dirt', MUD = 'dirt', SAND = 'dirt', GRASS = 'dirt',
  FOREST_FLOOR = 'dirt', FOREST = 'dirt', SANDY_DIRT = 'dirt',
  SNOW = 'snow', ICE = 'snow', SNOW_DEEP = 'snow',
}

function M.ofGround(name)
  if type(name) ~= 'string' then return nil end
  return GROUND[name:upper()]
end

-- One word to a kind ('Gravel', 'asphalt' -> 'gravel', 'tarmac'), nil when it is none of them.
function M.word(w)
  if type(w) ~= 'string' then return nil end
  return WORDS[w:lower():gsub('[^%a]', '')]
end

-- An organiser's Surface value: "gravel", "tarmac and gravel", "gravel, tarmac 0-1.2 km", "gravel; tarmac 0 - 0.8".
-- lengthKm: the stage's length, to place a range given in km (without it, a range is dropped and the kind counted as
-- a mention only). Returns the parts, or nil and why when no kind can be read in it.
-- The first kind named is the stage's surface wherever a range does not say otherwise.
function M.parse(text, lengthKm)
  if type(text) ~= 'string' then return nil, 'empty' end
  local main, ranges, mentioned = nil, {}, {}
  text = text:gsub('%s+[Aa][Nn][Dd]%s+', ', ')
  for piece in (text .. ','):gmatch('([^,;/]+)[,;/]') do
    for word in piece:gmatch('[%a_]+') do
      local k = M.word(word)
      if k then
        local a, b = piece:match('(%d+[%.]?%d*)%s*%-%s*(%d+[%.]?%d*)')
        a, b = tonumber(a), tonumber(b)
        if a and b and b > a and type(lengthKm) == 'number' and lengthKm > 0 then
          ranges[#ranges + 1] = { kind = k, from = math.max(0, a / lengthKm), to = math.min(1, b / lengthKm) }
        elseif a and b then
          -- (a range with no length to place it on: a mention, never the stage's main surface)
          mentioned[#mentioned + 1] = k
        elseif not main then
          main = k
        else
          mentioned[#mentioned + 1] = k
        end
        break
      end
    end
  end
  if not main and #ranges == 0 and #mentioned == 0 then return nil, 'no surface named' end
  if not main and #ranges == 0 then main = table.remove(mentioned, 1) end
  if not main then
    -- (only ranges: the longest is the stage's surface outside them)
    local best, bestL = nil, -1
    for _, r in ipairs(ranges) do if r.to - r.from > bestL then best, bestL = r.kind, r.to - r.from end end
    main = best
  end
  local parts = { { kind = main, from = 0, to = 1 } }
  table.sort(ranges, function(x, y) return x.from < y.from end)
  for _, r in ipairs(ranges) do parts = M.paint(parts, r.kind, r.from, r.to) end
  parts = M.merge(parts)
  -- ("tarmac and gravel" with no ranges: both said, nothing placed -- the second is kept as a mention)
  if #mentioned > 0 and #parts == 1 then parts.mixed = mentioned end
  -- (the kind named first leads, even where a range covers as much of the stage)
  parts.main = main
  return parts
end

-- parts with [from, to] painted as kind
function M.paint(parts, kind, from, to)
  local out = {}
  for _, p in ipairs(parts) do
    if p.to <= from or p.from >= to then out[#out + 1] = p
    else
      if p.from < from then out[#out + 1] = { kind = p.kind, from = p.from, to = from } end
      if p.to > to then out[#out + 1] = { kind = p.kind, from = to, to = p.to } end
    end
  end
  out[#out + 1] = { kind = kind, from = from, to = to }
  table.sort(out, function(x, y) return x.from < y.from end)
  return out
end

-- neighbouring parts of one kind joined
function M.merge(parts)
  local out = {}
  for _, p in ipairs(parts) do
    local last = out[#out]
    if last and last.kind == p.kind then last.to = p.to
    elseif p.to > p.from then out[#out + 1] = { kind = p.kind, from = p.from, to = p.to } end
  end
  out.mixed = parts.mixed
  return out
end

M.BIN = 0.02          -- samples are pooled in bins of this much of the stage (2 %: 200 m on a 10 km stage)
M.MIN_PART = 0.04     -- a run of one kind shorter than this (4 %) is folded into its neighbours: a bridge deck or a
                      -- tarmac junction on a gravel stage is not a change of surface

-- What a drive's samples say: samples { { f, kind }... } (f the fraction of the stage, kind from ofGround). nil
-- when there are too few to say anything (under a third of the stage's bins have one).
function M.fromSamples(samples)
  if type(samples) ~= 'table' then return nil end
  local n = math.floor(1 / M.BIN + 0.5)
  local bins = {}
  for _, s in ipairs(samples) do
    local f, k = tonumber(s[1]), s[2]
    if f and f >= 0 and f <= 1 and IS_KIND[k] then
      local b = math.min(n, math.floor(f / M.BIN) + 1)
      bins[b] = bins[b] or {}
      bins[b][k] = (bins[b][k] or 0) + 1
    end
  end
  local kinds, have = {}, 0
  for b = 1, n do
    local best, bestC = nil, 0
    for k, c in pairs(bins[b] or {}) do if c > bestC then best, bestC = k, c end end
    kinds[b] = best
    if best then have = have + 1 end
  end
  if have < n / 3 then return nil end
  -- (a bin with no sample takes the kind of the nearest bin that had samples: read from the sampled bins only, so
  --  a gap splits between its two sides rather than taking the first side's kind all the way across)
  local sampled = {}
  for b = 1, n do sampled[b] = kinds[b] end
  for b = 1, n do
    if not sampled[b] then
      for d = 1, n do
        local k = sampled[b - d] or sampled[b + d]
        if k then kinds[b] = k break end
      end
    end
  end
  local parts = {}
  for b = 1, n do parts[#parts + 1] = { kind = kinds[b], from = (b - 1) * M.BIN, to = math.min(1, b * M.BIN) } end
  parts = M.merge(parts)
  -- short runs folded in, shortest first, until none is left
  while #parts > 1 do
    local si, sl = nil, math.huge
    for i, p in ipairs(parts) do
      local l = p.to - p.from
      if l < M.MIN_PART and l < sl then si, sl = i, l end
    end
    if not si then break end
    local p = parts[si]
    local prev, nxt = parts[si - 1], parts[si + 1]
    local into = (prev and (not nxt or prev.to - prev.from >= nxt.to - nxt.from)) and prev or nxt
    if into == prev then prev.to = p.to else nxt.from = p.from end
    table.remove(parts, si)
    parts = M.merge(parts)
  end
  parts[1].from, parts[#parts].to = 0, 1
  return parts
end

-- The shares of each kind ({ gravel = 0.82, tarmac = 0.18 }) and the main one.
function M.shares(parts)
  local sh, main, mainS = {}, nil, -1
  for _, p in ipairs(parts or {}) do sh[p.kind] = (sh[p.kind] or 0) + (p.to - p.from) end
  for _, k in ipairs(M.KINDS) do if (sh[k] or 0) > mainS then main, mainS = k, sh[k] or 0 end end
  return sh, main
end

-- The surface for the menu: { main, parts, mixed, source = 'organiser' | 'driven' }, or nil.
--   organiserText  the stage's Surface value (nil without one)
--   lengthKm       for an organiser's ranges
--   driven         the parts kept from your last drive (nil without)
function M.forMenu(organiserText, lengthKm, driven)
  local parts, source = nil, nil
  if organiserText then parts = M.parse(organiserText, lengthKm) source = 'organiser' end
  if not parts and type(driven) == 'table' and #driven > 0 then parts, source = driven, 'driven' end
  if not parts then return nil end
  local sh, main = M.shares(parts)
  if parts.main and (sh[parts.main] or 0) >= (sh[main] or 0) then main = parts.main end
  local out = { main = main, source = source, mixed = parts.mixed, parts = {} }
  for i, p in ipairs(parts) do
    out.parts[i] = { kind = p.kind, from = math.floor(p.from * 1000 + 0.5) / 1000, to = math.floor(p.to * 1000 + 0.5) / 1000 }
  end
  return out
end

return M
