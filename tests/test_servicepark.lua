-- The service park generator (earthRally/servicePark) on small made-up worlds: lots found from stalls, the kind of
-- spot chosen (area, lot, yard, street) and why the others fail, and the layout it puts down.
-- (Real places: tools/service_park_samples.py runs it on a pack's stops and draws the results.)
local T = dofile(TESTS .. '/testlib.lua')
local sp = require('earthRally/servicePark')

local function road(x0, y0, x1, y1, cls, half)
  local pts, n = {}, 20
  for i = 0, n do pts[#pts + 1] = { x0 + (x1 - x0) * i / n, y0 + (y1 - y0) * i / n } end
  return { pts = pts, class = cls or 'residential', half = half or 3.5 }
end
-- rows of stalls: a lot of `rows` row pairs (nose to nose), `n` stalls a row, its corner at (x0, y0), along +x
local function stalls(x0, y0, n, pairs_)
  local out = {}
  for p = 0, pairs_ - 1 do
    local y = y0 + p * 16.5
    for i = 0, n - 1 do
      out[#out + 1] = { x = x0 + 1.25 + i * 2.5, y = y + 2.5, heading = 270 }
      out[#out + 1] = { x = x0 + 1.25 + i * 2.5, y = y + 7.5, heading = 90 }
    end
  end
  return out
end
local function square(cx, cy, h)
  return { { cx - h, cy - h }, { cx + h, cy - h }, { cx + h, cy + h }, { cx - h, cy + h } }
end
local function count(layout, kind, pred)
  local n = 0
  for _, it in ipairs(layout.items) do if it.kind == kind and (not pred or pred(it)) then n = n + 1 end end
  return n
end

------------------------------------------------------------------------------------------ geometry

do
  -- a 40 x 10 rectangle turned 30 degrees
  local a = math.rad(30)
  local ux, uy = math.cos(a), math.sin(a)
  local pts = {}
  for _, s in ipairs({ { -20, -5 }, { 20, -5 }, { 20, 5 }, { -20, 5 }, { 0, 0 }, { 5, 2 } }) do
    pts[#pts + 1] = { 7 + ux * s[1] - uy * s[2], 3 + uy * s[1] + ux * s[2] }
  end
  local r = sp.minRect(pts)
  T.near(r.hl, 20, 1e-6, 'minRect: half length')
  T.near(r.hw, 5, 1e-6, 'minRect: half width')
  T.near(r.cx, 7, 1e-6, 'minRect: centre x')
  T.near(math.abs(r.ux * ux + r.uy * uy), 1, 1e-6, 'minRect: long axis')
  T.check(sp._segHits(sp.rect(0, 0, 1, 0, 10, 5), -20, 0, 20, 0, 0), 'segHits: through')
  T.check(not sp._segHits(sp.rect(0, 0, 1, 0, 10, 5), -20, 6, 20, 6, 0), 'segHits: beside')
  T.check(not sp._segHits(sp.rect(0, 0, 1, 0, 10, 5), -20, 4.5, 20, 4.5, 1), 'segHits: within the margin')
end

------------------------------------------------------------------------------------------ lots from stalls

do
  -- two row pairs of 24 stalls (60 m), the pairs 16.5 m apart: one lot ~60 x 26.5 m
  local lots = sp.lotsFromStalls(stalls(0, 0, 24, 2))
  T.check(#lots == 1, 'stalls: one lot (' .. #lots .. ')')
  local r = lots[1].rect
  T.near(2 * r.hl, 60, 0.6, 'stalls: lot length')
  T.near(2 * r.hw, 26.5, 0.6, 'stalls: lot width')
  T.near(r.cx, 30, 0.5, 'stalls: lot centre x')
  -- two lots 60 m apart stay two; a lone handful of stalls is no lot
  local two = stalls(0, 0, 20, 1)
  for _, s in ipairs(stalls(0, 80, 20, 1)) do two[#two + 1] = s end
  for _, s in ipairs(stalls(200, 0, 2, 1)) do two[#two + 1] = s end
  T.check(#sp.lotsFromStalls(two) == 2, 'stalls: two lots, the four stalls not a lot')
end

------------------------------------------------------------------------------------------ the kind of spot

local function flat() return 100 end

do
  -- a road along y = -10; a lot of 60 x 26.5 just north of it, round the point
  local w = { roads = { road(-400, -10, 400, -10) }, stalls = stalls(-30, -4, 24, 2), ground = flat }
  local best = sp.generate(w)
  T.check(best and best.kind == 'lot', 'lot: chosen (' .. tostring(best and best.kind) .. ')')
  T.check(best and not best.small, 'lot: at the preferred size')
  T.check(best and sp.inside(sp.lotsFromStalls(w.stalls)[1].rect, best.rect.cx, best.rect.cy), 'lot: inside it')
  -- its road side faces the road (south): the entrance and exit near y = -10
  local lay = best.layout
  T.check(lay.lane[1][2] < -5 and lay.lane[#lay.lane][2] < -5, 'lot: in and out from the road')
  T.check(count(lay, 'tcIn') == 2 and count(lay, 'tcOut') == 2, 'layout: two Service in and two Service out boards')
  T.check(count(lay, 'tcWarnIn') == 1 and count(lay, 'tcWarnOut') == 1, 'layout: a warning before each')
  T.check(count(lay, 'tent', function(it) return it.own end) == 1, 'layout: one tent is yours')
  T.check(count(lay, 'tent') >= 5, 'layout: other crews fill the park (' .. count(lay, 'tent') .. ' tents)')
  T.check(lay.stops.bay and sp.inside(best.rect, lay.stops.bay.cx, lay.stops.bay.cy), 'layout: your bay in the park')
  T.check(lay.stops.inAt and lay.stops.outAt, 'layout: the in and out places')
  -- every tent inside the park
  local all = true
  for _, it in ipairs(lay.items) do
    if it.kind == 'tent' and not sp.inside(best.rect, it.x, it.y) then all = false end
  end
  T.check(all, 'layout: every tent inside the park')

  -- a building over the lot: not the lot any more
  w.buildings = { square(0, 10, 25) }
  local b2, cands = sp.generate(w)
  T.check(b2 and b2.kind ~= 'lot', 'building: the lot not used (' .. tostring(b2 and b2.kind) .. ')')
  local why
  for _, c in ipairs(cands) do if c.kind == 'lot' then why = c.why end end
  T.check(why == 'a building in the way', 'building: why (' .. tostring(why) .. ')')
end

do
  -- an L-shaped lot: its rectangle takes in the grass inside the L; the park stays on the paving
  local st = stalls(0, 0, 24, 2)
  for _, s in ipairs(stalls(0, 33, 4, 3)) do st[#st + 1] = s end
  local w = { roads = { road(-400, -10, 400, -10) }, stalls = st, ground = flat }
  T.check(#sp.lotsFromStalls(st) == 1, 'L lot: one lot')
  local best = sp.generate(w)
  T.check(best and best.kind == 'lot', 'L lot: chosen (' .. tostring(best and best.kind) .. ')')
  T.check(best and sp._pavedShare(w, best.rect) >= sp.PAVED_SHARE, 'L lot: the park on the paving')
  T.check(best and best.rect.cy < 20, 'L lot: in the long arm')
  local grass = sp.rect(30, 55, 1, 0, 28, 13)
  T.check(sp._pavedShare(w, grass) < 0.5, 'L lot: the grass inside the L is not paving')
end

do
  -- the warning board before Service in stands by a road
  local w = { roads = { road(-400, -10, 400, -10) }, stalls = stalls(-30, -4, 24, 2), ground = flat }
  local best = sp.generate(w)
  local ok = false
  for _, it in ipairs(best.layout.items) do
    if it.kind == 'tcWarnIn' then ok = math.abs(math.abs(it.y + 10) - 4.5) < 0.01 end
  end
  T.check(ok, 'warning in: on the verge')
end

do
  -- the organiser's area wins over a lot as near
  local w = { roads = { road(-400, -10, 400, -10) }, stalls = stalls(-30, -4, 24, 2), ground = flat,
              area = { { -40, 40 }, { 40, 40 }, { 40, 80 }, { -40, 80 } } }
  local best = sp.generate(w)
  T.check(best and best.kind == 'area', 'area: chosen (' .. tostring(best and best.kind) .. ')')
end

do
  -- open ground only: a road and nothing else -> a yard beside it
  local w = { roads = { road(-400, 0, 400, 0) }, ground = flat }
  local best = sp.generate(w)
  T.check(best and best.kind == 'yard', 'yard: chosen on open ground (' .. tostring(best and best.kind) .. ')')
  T.check(best and math.abs(best.rect.cy) >= 3.5 + sp.ROAD_GAP_M + best.rect.hw - 0.01, 'yard: off the road')

  -- woods both sides, the verge clear: a street park
  w.trees = {}
  for x = -400, 400, 4 do
    for y = 9, 80, 4 do w.trees[#w.trees + 1] = { x, y } w.trees[#w.trees + 1] = { x, -y } end
  end
  local b2, cands = sp.generate(w)
  T.check(b2 and b2.kind == 'street', 'street: chosen in the woods (' .. tostring(b2 and b2.kind) .. ')')
  local treeWhy = false
  for _, c in ipairs(cands) do if c.kind == 'yard' and c.why and c.why:find('trees') then treeWhy = true end end
  T.check(treeWhy, 'street: the yards failed on trees')
  if b2 then
    T.check(count(b2.layout, 'tent', function(it) return it.own end) == 1, 'street: one tent is yours')
    T.check(b2.layout.stops.bay ~= nil, 'street: your bay')
  end

  -- a big road only: no street park on it, and no yard beside it
  local big = sp.generate({ roads = { road(-400, 0, 400, 0, 'primary', 5) }, trees = w.trees, ground = flat })
  T.check(big == nil, 'big road: nothing (' .. tostring(big and big.kind) .. ')')
end

do
  -- steep ground: a yard on a 10 % slope fails, the flat lot does not
  local w = { roads = { road(-400, 0, 400, 0) }, ground = function(x, y) return y * 0.10 end }
  local best, cands = sp.generate(w)
  local flatWhy = false
  for _, c in ipairs(cands) do if c.why and c.why:find('not flat') then flatWhy = true end end
  T.check(flatWhy, 'slope: a steep spot fails')
  T.check(best == nil or best.kind == 'street', 'slope: no yard on it (' .. tostring(best and best.kind) .. ')')
end

do
  -- nothing within reach: nil, and the candidates say why
  local best, cands = sp.generate({ roads = { road(1000, -400, 1000, 400) }, ground = flat })
  T.check(best == nil, 'far: nothing')
  T.check(type(cands) == 'table', 'far: the candidates list')
end

T.done('test_servicepark')
