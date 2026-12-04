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
  -- a road along y = -10; a lot of 60 x 26.5 just north of it, round the point: used whole, one way in
  local w = { roads = { road(-400, -10, 400, -10) }, stalls = stalls(-30, -4, 24, 2), ground = flat }
  local best = sp.generate(w, { cars = 8 })
  T.check(best and best.kind == 'lot' and best.whole, 'lot: chosen whole (' .. tostring(best and best.kind) .. ')')
  local lay = best.layout
  T.check(lay.lane[1][2] < -5 and lay.lane[#lay.lane][2] < -5, 'lot: in and out from the road')
  T.check(lay.combined and count(lay, 'tcInOut') == 2 and count(lay, 'tcIn') == 0,
    'lot: one way in, one combined control (' .. count(lay, 'tcInOut') .. ')')
  T.check(count(lay, 'tcWarnIn') == 1, 'layout: a warning before the way in')
  T.check(count(lay, 'tent', function(it) return it.own end) == 1, 'layout: one tent is yours')
  -- a pitch on the grid for each of the field's crews
  T.check(count(lay, 'tent') == 8, 'layout: a tent for each crew (' .. count(lay, 'tent') .. ' tents)')
  local clear = true
  for _, it in ipairs(lay.items) do
    if it.kind == 'tent' and math.sqrt((it.x - lay.stops.inAt[1]) ^ 2 + (it.y - lay.stops.inAt[2]) ^ 2) < sp.BOARD_CLEAR_M - 1.5 then
      clear = false
    end
  end
  T.check(clear, 'layout: no tent on the boards')
  -- a way through: from the road, into your place, back to the road
  T.check(lay.route and lay.route.len > 0 and #lay.lane >= 3, 'route: found')
  local last = lay.lane[#lay.lane]
  T.check(math.abs(last[2] + 10) < 1, 'route: back on the road')
  local R = sp.lotsFromStalls(w.stalls)[1].rect
  T.check(lay.stops.bay and sp.inside(R, lay.stops.bay.cx, lay.stops.bay.cy, -1), 'layout: your bay in the lot')
  T.check(lay.stops.inAt == lay.stops.outAt, 'layout: in and out at the same place')

  -- a field far bigger than the lot: the organisers' lot still (Aidan, 2026-12-03), as many crews as it holds
  local huge = sp.generate(w, { cars = 100 })
  T.check(huge and huge.kind == 'lot' and huge.whole and huge.score - best.score <= 100 * sp.SHORT_W_ORGANISED,
    'lot: kept for a field it cannot hold, its shortfall counted lightly (' .. tostring(huge and huge.score) .. ')')

  -- a road on the far side too: in by one, out by the other
  w.roads[2] = road(-400, 32, 400, 32)
  local b2 = sp.generate(w, { cars = 6 })        -- (a field the lot holds with both ways in)
  T.check(b2 and not b2.layout.combined and count(b2.layout, 'tcIn') == 2 and count(b2.layout, 'tcOut') == 2,
    'two roads: Service in and Service out apart')

  -- a building over the lot: its places gone, the lot not used
  w.roads[2] = nil
  w.buildings = { square(0, 10, 35) }
  local b3, cands = sp.generate(w, { cars = 10 })
  T.check(b3 and b3.kind ~= 'lot', 'building: the lot not used (' .. tostring(b3 and b3.kind) .. ')')
  local why
  for _, c in ipairs(cands) do if c.kind == 'lot' then why = c.why end end
  T.check(why and why:find('too small'), 'building: why (' .. tostring(why) .. ')')
end

do
  -- the lot's outline and its driveway, as the map has them: the way in where the driveway crosses it
  local poly = { { -32, -6 }, { 32, -6 }, { 32, 25 }, { -32, 25 } }
  local w = { roads = { road(-400, -30, 400, -30) }, stalls = stalls(-30, -4, 24, 2), lots = { poly }, ground = flat,
              access = { road(-400, -30, 400, -30), road(20, -30, 20, 0, 'service', 2.5) } }
  w.access[2].subclass = 'driveway'
  local best = sp.generate(w, { cars = 10 })
  T.check(best and best.whole and best.layout.combined, 'driveway: one combined control')
  T.check(best and math.abs(best.entIn.x - 20) < 1, 'driveway: the way in at the driveway (' ..
    tostring(best and best.entIn.x) .. ')')
  -- an aisle down the lot's middle: the way through keeps to the driveway and the aisle, not across the stalls
  w.access[3] = road(-32, 9.25, 32, 9.25, 'service', 3)
  w.access[3].subclass = 'parking_aisle'
  w.access[2] = road(20, -30, 20, 9.25, 'service', 2.5)
  w.access[2].subclass = 'driveway'
  local b2 = sp.generate(w, { cars = 10 })
  local rt = b2.layout.route
  T.check(b2.entIn and math.abs(b2.entIn.x - 20) < 1 and b2.layout.combined, 'aisle: its ends at the outline are no ways in')
  T.check(rt and rt.onLot <= 12, 'aisle: the way keeps to the driveway and aisle (' .. tostring(rt and rt.onLot) .. ' m across stalls)')
end

do
  -- an L-shaped lot: used whole
  local st = stalls(0, 0, 24, 2)
  for _, s in ipairs(stalls(0, 33, 4, 3)) do st[#st + 1] = s end
  local w = { roads = { road(-400, -10, 400, -10) }, stalls = st, ground = flat }
  T.check(#sp.lotsFromStalls(st) == 1, 'L lot: one lot')
  local best = sp.generate(w, { cars = 10 })
  T.check(best and best.kind == 'lot', 'L lot: chosen (' .. tostring(best and best.kind) .. ')')
end

do
  -- a bigger lot a little further beats a small one at the point
  local small = stalls(-12, 4, 9, 1)               -- 18 stalls: 6 crews, at the point
  local big = stalls(60, 4, 24, 2)                 -- 32 crews, 60 m off
  local all = {}
  for _, s in ipairs(small) do all[#all + 1] = s end
  for _, s in ipairs(big) do all[#all + 1] = s end
  local best = sp.generate({ roads = { road(-400, -6, 400, -6) }, stalls = all, ground = flat },
    { cars = 10, noYards = true, noStreets = true })
  T.check(best and best.kind == 'lot' and best.rect.cx > 50, 'size: the bigger lot (' ..
    tostring(best and best.rect.cx) .. ')')

  -- two lots as big: the one the organiser's own point is in, though further
  local two = stalls(-80, 4, 24, 2)
  for _, s in ipairs(stalls(30, 4, 24, 2)) do two[#two + 1] = s end
  local b2 = sp.generate({ roads = { road(-400, -6, 400, -6) }, stalls = two, ground = flat, hints = { { -50, 15 } } },
    { cars = 10 })
  T.check(b2 and b2.rect.cx < 0, 'hint: the lot the organiser\'s point is in (' .. tostring(b2 and b2.rect.cx) .. ')')
end

do
  -- a parc exposé: the stop's type, else the nearest typed place round it
  T.check(sp.purposeOf('parc_expose') == 'parc', 'purpose: parc exposé')
  T.check(sp.purposeOf('service') == 'service', 'purpose: service')
  T.check(sp.purposeOf('other', { { type = 'parc_expose', d = 60 }, { type = 'service', d = 110 } }) == 'parc',
    'purpose: the nearest says parc exposé')
  T.check(sp.purposeOf('other', { { type = 'service', d = 170 } }) == 'service', 'purpose: the nearest says service')
  T.check(sp.purposeOf(nil) == 'service', 'purpose: none said')
  local w = { roads = { road(-400, -10, 400, -10) }, stalls = stalls(-30, -4, 24, 2), ground = flat }
  local best = sp.generate(w, { purpose = 'parc' })
  T.check(best and count(best.layout, 'tent') == 0, 'parc: no tents')
  T.check(best and count(best.layout, 'car', function(it) return it.own end) == 1, 'parc: one place is yours')
  -- as many cars as the field: 30 of the 96 stalls
  local b30 = sp.generate(w, { purpose = 'parc', cars = 30 })
  T.check(b30 and count(b30.layout, 'car') == 30, 'parc: the field (' .. (b30 and count(b30.layout, 'car') or 0) .. ' cars)')
  -- a field bigger than anywhere: as many as fit
  local b200 = sp.generate(w, { purpose = 'parc', cars = 200 })
  T.check(b200 and count(b200.layout, 'car') >= 60, 'parc: as many as fit (' .. (b200 and count(b200.layout, 'car') or 0) .. ')')

  -- on a street and nothing else: the line of cars both sides of it, long enough for the field
  local st = sp.generate({ roads = { road(-400, 0, 400, 0) }, ground = flat, trees = { { 0, 30 } } }, { purpose = 'parc', cars = 50 })
  T.check(st and st.kind == 'street', 'parc street: chosen (' .. tostring(st and st.kind) .. ')')
  T.check(st and count(st.layout, 'car') == 50, 'parc street: the field (' .. (st and count(st.layout, 'car') or 0) .. ' cars)')

  -- coming from the west, going east: Service in at the west end
  local function xOf(lay, kind)
    for _, it in ipairs(lay.items) do if it.kind == kind then return it.x end end
  end
  local streetW = { roads = { road(-400, 0, 400, 0) }, ground = flat, trees = { { 0, 30 } } }
  local we = sp.generate(streetW, { purpose = 'parc', cars = 50, from = { { -3000, 0 } }, to = { { 3000, 50 } } })
  T.check(we and xOf(we.layout, 'tcIn') < xOf(we.layout, 'tcOut'), 'reach: in from the west')
  local ew = sp.generate(streetW, { purpose = 'parc', cars = 50, from = { { 3000, 0 } }, to = { { -3000, 50 } } })
  T.check(ew and xOf(ew.layout, 'tcIn') > xOf(ew.layout, 'tcOut'), 'reach: in from the east')
  -- the yellow warning on the way the cars come in, before Service in
  T.check(we and xOf(we.layout, 'tcWarnIn') < xOf(we.layout, 'tcIn') - 15, 'warning: before the way in, from the west')
  T.check(ew and xOf(ew.layout, 'tcWarnIn') > xOf(ew.layout, 'tcIn') + 15, 'warning: before the way in, from the east')
  -- a way to drive down the street between the lines of cars, and your stop in it
  T.check(we and we.layout.route and we.layout.route.len > 0, 'parc street: a way down it between the cars')
  local bay
  for _, it in ipairs(we.layout.items) do if it.kind == 'bay' then bay = it end end
  T.check(bay and bay.inLane and math.abs(bay.y) < 1.5, 'parc street: your stop in the lane (' .. tostring(bay and bay.y) .. ')')
  -- in and out both from the east on a lone road: the cars turn round, the gate out missed but the park kept
  -- (a service park: a yard beside the road meets both: in, out, and back past it on the road, not through it)
  local both = sp.generate(streetW, { from = { { 3000, 0 } }, to = { { 3000, 50 } } })
  T.check(both and both.kind == 'yard' and not both.gatesMissed, 'reach: in and out the same way: a yard beside the road (' ..
    tostring(both and both.kind) .. ')')
  -- (a parc exposé, the whole field on the street rather than half of it in a yard: the cars turning round, the
  -- gate out missed but the park kept)
  local both2 = sp.generate(streetW, { purpose = 'parc', cars = 50, from = { { 3000, 0 } }, to = { { 3000, 50 } } })
  T.check(both2 and both2.gatesMissed == 1, 'reach: one gate missed, not all dropped (' .. tostring(both2 and both2.gatesMissed) .. ')')

  -- a narrow street: cars on the right only, leaving a lane
  local narrow = { roads = { road(-400, 0, 400, 0, 'residential', 3.0) }, ground = flat }
  local nb = sp.generate(narrow, { purpose = 'parc', cars = 30 })
  local left = 0
  for _, it in ipairs(nb and nb.layout.items or {}) do if it.kind == 'car' and it.y > 0 then left = left + 1 end end
  T.check(nb and nb.kind == 'street' and nb.layout.sides == 1 and left == 0, 'narrow street: one side only')
  T.check(sp.parcSides(2.0) == 0, 'too narrow: no line of cars')
  -- a tree on the verge: no car stands on it
  local treed = { roads = { road(-400, 0, 400, 0) }, ground = flat, trees = { { 0, -6.2 } } }
  local tb = sp.generate(treed, { purpose = 'parc', cars = 50 })
  local onTree = false
  for _, it in ipairs(tb and tb.layout.items or {}) do
    if it.kind == 'car' and not it.empty and math.abs(it.x) < 1.5 and math.abs(it.y + 6.2) < 2.5 then onTree = true end
  end
  T.check(tb and tb.kind == 'street' and not onTree, 'parc street: no car on a tree')

  -- a dead-end street off a trunk road (no parc on it): its far end leads nowhere, so no line of cars on it
  local de = { roads = { road(-200, 0, 100, 0), road(100, -400, 100, 400, 'trunk', 6) }, ground = flat }
  local b, cands = sp.generate(de, { purpose = 'parc', cars = 30 })
  local why
  for _, c in ipairs(cands) do if c.kind == 'street' and c.rect.cy > -5 and c.rect.cy < 5 and not why then why = c.why end end
  T.check(not (b and b.kind == 'street' and math.abs(b.rect.cy) < 5), 'reach: not on the dead end (' .. tostring(b and b.kind) .. ')')
  T.check(why == 'no road to its controls', 'reach: why (' .. tostring(why) .. ')')
end

do
  -- a lot walled in by buildings all round: no way through, so not used
  local w = { roads = { road(-400, -19, 400, -19) }, stalls = stalls(-30, -4, 24, 2), ground = flat,
              buildings = { { { -40, -16 }, { 40, -16 }, { 40, -12 }, { -40, -12 } }, { { -40, 30 }, { 40, 30 }, { 40, 34 }, { -40, 34 } },
                            { { -40, -16 }, { -36, -16 }, { -36, 34 }, { -40, 34 } }, { { 36, -16 }, { 40, -16 }, { 40, 34 }, { 36, 34 } } } }
  local best, cands = sp.generate(w, { cars = 10 })
  T.check(best and best.kind ~= 'lot', 'walled lot: not used (' .. tostring(best and best.kind) .. ')')
  local none = false
  for _, c in ipairs(cands) do if c.kind == 'lot' and c.why == 'no way through' then none = true end end
  T.check(none, 'walled lot: no way through')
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
  -- coming from the west or the east: Service in at that end
  local function xOf(lay, kind)
    for _, it in ipairs(lay.items) do if it.kind == kind then return it.x end end
  end
  local yw = sp.generate(w, { noStreets = true, from = { { -3000, 0 } }, to = { { 3000, 50 } } })
  local ye = sp.generate(w, { noStreets = true, from = { { 3000, 0 } }, to = { { -3000, 50 } } })
  T.check(yw and yw.kind == 'yard' and xOf(yw.layout, 'tcIn') < xOf(yw.layout, 'tcOut'), 'yard: in from the west')
  T.check(ye and ye.kind == 'yard' and xOf(ye.layout, 'tcIn') > xOf(ye.layout, 'tcOut'), 'yard: turned, in from the east')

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
    -- the way in to your place on the verge and out again: never through another crew's tent
    local through = false
    local lane = b2.layout.lane
    for _, it in ipairs(b2.layout.items) do
      if it.kind == 'tent' and not it.own then
        local r = sp.rect(it.x, it.y, it.dx, it.dy, sp.TENT_D / 2, sp.TENT_W / 2)
        for q = 2, #lane do
          for t = 0, 20 do
            local x = lane[q - 1][1] + (lane[q][1] - lane[q - 1][1]) * t / 20
            local y = lane[q - 1][2] + (lane[q][2] - lane[q - 1][2]) * t / 20
            if sp.inside(r, x, y) then through = true end
          end
        end
      end
    end
    T.check(lane and #lane >= 5 and not through, 'street: the way to your place clear of the other tents')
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


do
  -- a lot with a dead-end road on its far side: in and out by the near road, one combined control
  local w = { roads = { road(-400, -10, 400, -10), road(-20, 32, 20, 32) }, stalls = stalls(-30, -4, 24, 2), ground = flat }
  local best = sp.generate(w, { noYards = true, noStreets = true })
  T.check(best and best.whole and best.layout.combined and best.entIn.y < 0,
    'lot: the dead end not used, one combined control (' .. tostring(best and best.layout.combined) .. ')')

end

do
  -- a whole lot's ways through its crews: any road well inside its outline (not one along its edge, not a big road)
  local c = { whole = true, poly = { { -32, -6 }, { 32, -6 }, { 32, 25 }, { -32, 25 } } }
  T.check(sp.deepIn(c, { 0, 10 }), 'deep in: a road through the middle of the lot')
  T.check(not sp.deepIn(c, { 0, -5 }), 'deep in: not a road along its edge')
  T.check(not sp.deepIn(c, { 0, 10, big = true }), 'deep in: not a big road')
  T.check(sp.deepIn(c, { 0, -5, lotWay = true }), 'deep in: an aisle anywhere in it')
end

------------------------------------------------------------------------------------------ the service grid

-- (is (x, y) on one of the layout's ways (kinds: only those), within m of its middle line (default: its half width)?)
local function onWay(lay, x, y, kinds, m)
  for _, wy in ipairs(lay.ways or {}) do
    if not kinds or kinds[wy.kind] then
      local dx, dy = wy[3] - wy[1], wy[4] - wy[2]
      local l2 = dx * dx + dy * dy
      local t = l2 > 0 and math.max(0, math.min(1, ((x - wy[1]) * dx + (y - wy[2]) * dy) / l2)) or 0
      if math.sqrt((wy[1] + dx * t - x) ^ 2 + (wy[2] + dy * t - y) ^ 2) <= (m or wy.half) then return true end
    end
  end
  return false
end
-- (where a tent's open side looks onto a lane's middle line: how far in front of it, or nil)
local function laneAhead(lay, it)
  for d = 2, 14, 0.25 do
    if onWay(lay, it.x + it.dx * d, it.y + it.dy * d, { lane = true }, 0.15) then return d end
  end
end
local function gridChecks(lay, name)
  local facing, clear = true, true
  for _, it in ipairs(lay.items) do
    if it.kind == 'tent' then
      if not laneAhead(lay, it) then facing = false end
      for _, q in ipairs(sp.corners(sp.rect(it.x, it.y, it.dx, it.dy, sp.TENT_D / 2, sp.TENT_W / 2))) do
        if onWay(lay, q[1], q[2], nil, sp.GRID_LANE_W / 2 - 0.05) then clear = false end
      end
    end
  end
  T.check(facing, name .. ': every tent open to its lane')
  T.check(clear, name .. ': no tent on a lane')
  -- the ways all joined up (a way meets another where it comes within half a lane of its middle line)
  local ways = lay.ways
  local seen, stack = { [1] = true }, { 1 }
  local function meets(a, b)
    for _, e in ipairs({ { a[1], a[2], b }, { a[3], a[4], b }, { b[1], b[2], a }, { b[3], b[4], a } }) do
      local w = e[3]
      local dx, dy = w[3] - w[1], w[4] - w[2]
      local l2 = dx * dx + dy * dy
      local t = l2 > 0 and math.max(0, math.min(1, ((e[1] - w[1]) * dx + (e[2] - w[2]) * dy) / l2)) or 0
      if math.sqrt((w[1] + dx * t - e[1]) ^ 2 + (w[2] + dy * t - e[2]) ^ 2) <= sp.GRID_LANE_W / 2 + 0.1 then return true end
    end
    return false
  end
  while #stack > 0 do
    local i = table.remove(stack)
    for j = 1, #ways do
      if not seen[j] and meets(ways[i], ways[j]) then seen[j] = true stack[#stack + 1] = j end
    end
  end
  local n = 0
  for _ in pairs(seen) do n = n + 1 end
  T.check(n == #ways, name .. ': its lanes all joined up (' .. n .. ' of ' .. #ways .. ')')
  -- no lane ends blind: each lane's ends meet a cross street, a way in or another lane
  local blind = 0
  for i, w in ipairs(ways) do
    if w.kind == 'lane' or w.kind == 'cross' then
      for _, e in ipairs({ { w[1], w[2] }, { w[3], w[4] } }) do
        local met = false
        for j, o in ipairs(ways) do
          if j ~= i then
            local dx, dy = o[3] - o[1], o[4] - o[2]
            local l2 = dx * dx + dy * dy
            local t = l2 > 0 and math.max(0, math.min(1, ((e[1] - o[1]) * dx + (e[2] - o[2]) * dy) / l2)) or 0
            if math.sqrt((o[1] + dx * t - e[1]) ^ 2 + (o[2] + dy * t - e[2]) ^ 2) <= sp.GRID_LANE_W / 2 + 0.6 then met = true end
          end
        end
        if not met then blind = blind + 1 end
      end
    end
  end
  T.check(blind == 0, name .. ': no lane or cross street ends blind (' .. blind .. ')')
  -- the warning before Service out: beside the way, on no crew's pitch
  local onPitch = false
  for _, it in ipairs(lay.items) do
    if it.kind == 'tcWarnOut' then
      for _, p in ipairs(lay.pitches or {}) do if sp.inside(p, it.x, it.y) then onPitch = true end end
      if onWay(lay, it.x, it.y, nil, nil) then onPitch = true end
      if math.sqrt((it.x - lay.stops.outAt[1]) ^ 2 + (it.y - lay.stops.outAt[2]) ^ 2) < sp.WARN_OUT_MIN_M - 0.01 then onPitch = true end
    end
  end
  T.check(not onPitch, name .. ': the warning before Service out on no pitch and no way, well before the boards')
  -- the way through: along the park's ways, from the road to the road (your bay aside), never turned back on itself
  local bay = lay.stops.bay
  local off, back = 0, 0
  for q = 2, #lay.lane - 1 do
    local p = lay.lane[q]
    local inBay = bay and math.abs(p[1] - bay.cx) < 0.01 and math.abs(p[2] - bay.cy) < 0.01
    if not inBay and not onWay(lay, p[1], p[2], nil, sp.GRID_LANE_W / 2 + 0.5) then off = off + 1 end
  end
  for q = 2, #lay.lane - 1 do
    local a, b, c = lay.lane[q - 1], lay.lane[q], lay.lane[q + 1]
    local ux, uy, vx, vy = b[1] - a[1], b[2] - a[2], c[1] - b[1], c[2] - b[2]
    local lu, lv = math.sqrt(ux * ux + uy * uy), math.sqrt(vx * vx + vy * vy)
    if lu > 0.5 and lv > 0.5 and (ux * vx + uy * vy) / (lu * lv) < -0.7 then back = back + 1 end
  end
  T.check(off == 0, name .. ': the way through on its lanes (' .. off .. ' points off them)')
  T.check(back == 0, name .. ': the way through never doubles back (' .. back .. ')')
  -- your stop: in front of your tent, off the lane where the pitch has room, clear of the tent
  local own
  for _, it in ipairs(lay.items) do if it.kind == 'tent' and it.own then own = it end end
  local d = own and laneAhead(lay, own)
  local ok = false
  if d and bay then
    local t = (bay.cx - own.x) * own.dx + (bay.cy - own.y) * own.dy
    local side = math.abs((bay.cx - own.x) * own.dy - (bay.cy - own.y) * own.dx)
    ok = side < 0.5 and t >= sp.TENT_D / 2 + sp.BAY_W / 2 - 0.01 and t <= d + 0.5
  end
  T.check(ok, name .. ': your stop in front of your tent')
  local bayItem
  for _, it in ipairs(lay.items) do if it.kind == 'bay' then bayItem = it end end
  if bayItem and not bayItem.inLane then
    local clear = true
    for _, q in ipairs(sp.corners(bay)) do
      if onWay(lay, q[1], q[2], { lane = true }, sp.GRID_LANE_W / 2 - 0.05) then clear = false end
    end
    T.check(clear, name .. ': your bay off the lane')
  end
end

do
  -- open ground: a grid of lanes and cross streets, the field's crews' tents either side of the lanes, on gravel
  local w = { roads = { road(-400, 0, 400, 0) }, ground = flat }
  local best = sp.generate(w, { cars = 30, noStreets = true })
  local lay = best and best.layout
  T.check(best and best.kind == 'yard' and lay.grid, 'grid: on open ground (' .. tostring(best and best.kind) .. ')')
  T.check(count(lay, 'tent') == 30, 'grid: a tent for each of the field\'s crews (' .. count(lay, 'tent') .. ')')
  local lanes, cross = 0, 0
  for _, wy in ipairs(lay.ways) do
    if wy.kind == 'lane' then lanes = lanes + 1 elseif wy.kind == 'cross' then cross = cross + 1 end
  end
  T.check(lanes >= 2 and cross >= 2, 'grid: lanes and cross streets (' .. lanes .. ', ' .. cross .. ')')
  T.check(lay.surface == 'gravel', 'grid: gravel in the country (' .. tostring(lay.surface) .. ')')
  gridChecks(lay, 'grid')
  -- in a town: paved
  w.buildings = {}
  for i = 0, 59 do w.buildings[#w.buildings + 1] = square(-150 + i * 5, -150, 1.5) end
  local town = sp.generate(w, { cars = 30, noStreets = true })
  T.check(town and town.layout.surface == 'asphalt', 'grid: paved in a town (' .. tostring(town and town.layout.surface) .. ')')
  -- a tree on the ground: no tent or lane on it, every tent still on a lane
  w.buildings = nil
  local first
  for _, it in ipairs(lay.items) do if it.kind == 'tent' and not it.own then first = first or it end end
  w.trees = { { first.x, first.y } }
  local treed = sp.generate(w, { cars = 30, noStreets = true })
  local on = false
  for _, it in ipairs(treed.layout.items) do
    if it.kind == 'tent' and math.abs(it.x - w.trees[1][1]) < 4 and math.abs(it.y - w.trees[1][2]) < 2.5 then on = true end
  end
  T.check(not on and not onWay(treed.layout, w.trees[1][1], w.trees[1][2]), 'grid: nothing on the tree')
  gridChecks(treed.layout, 'grid by a tree')
  -- the field's whole: a bigger field, a bigger park
  local big = sp.generate({ roads = { road(-400, 0, 400, 0) }, ground = flat }, { cars = 70, noStreets = true })
  T.check(big and count(big.layout, 'tent') == 70, 'grid: room for 70 (' .. tostring(big and count(big.layout, 'tent')) .. ')')
end

do
  -- a whole lot: its grid inside its outline
  local poly = { { -32, -6 }, { 32, -6 }, { 32, 45 }, { -32, 45 } }
  local w = { roads = { road(-400, -30, 400, -30) }, stalls = stalls(-30, -4, 24, 3), lots = { poly }, ground = flat,
              access = { road(-400, -30, 400, -30), road(20, -30, 20, -6, 'service', 2.5) } }
  w.access[2].subclass = 'driveway'
  local best = sp.generate(w, { cars = 16 })
  T.check(best and best.whole, 'lot grid: the lot (' .. tostring(best and best.kind) .. ')')
  local lay = best.layout
  local inside = true
  for _, it in ipairs(lay.items) do
    if it.kind == 'tent' then
      for _, q in ipairs(sp.corners(sp.rect(it.x, it.y, it.dx, it.dy, sp.TENT_D / 2, sp.TENT_W / 2))) do
        if not sp.inPoly(poly, q[1], q[2]) then inside = false end
      end
    end
  end
  T.check(inside, 'lot grid: every tent on the lot')
  T.check(count(lay, 'tent') == 16, 'lot grid: the field (' .. count(lay, 'tent') .. ')')
  T.check(lay.surface == 'lot', 'lot grid: on its own paving')
  gridChecks(lay, 'lot grid')
  -- its lanes the lot's own aisles: between its stall rows (9.25, 25.75) and along its edge above them (42)
  local onAisles, lanes = true, 0
  for _, wy in ipairs(lay.ways) do
    if wy.kind == 'lane' then
      lanes = lanes + 1
      local y = (wy[2] + wy[4]) / 2
      local near = false
      for _, ay in ipairs({ 9.25, 25.75, 42 }) do if math.abs(y - ay) < 0.5 then near = true end end
      if math.abs(wy[2] - wy[4]) > 0.5 or not near then onAisles = false end
    end
  end
  T.check(lanes > 0 and onAisles, 'lot grid: its lanes on the aisles between its stall rows')
end

do
  -- an L-shaped lot: the lanes on its short arm end short of the long arm's cross streets, and are closed by a cross
  -- street of their own (no lane ends blind)
  local poly = { { -45, -6 }, { 45, -6 }, { 45, 24 }, { 5, 24 }, { 5, 54 }, { -45, 54 } }
  local w = { roads = { road(-400, -30, 400, -30) }, stalls = stalls(-44, -4, 34, 1), lots = { poly }, ground = flat,
              access = { road(-400, -30, 400, -30), road(0, -30, 0, -6, 'service', 2.5) } }
  w.access[2].subclass = 'driveway'
  local best = sp.generate(w, { cars = 30 })
  T.check(best and best.whole and best.grid and #(best.grid.caps or {}) >= 1,
    'L lot: a lane end closed by its own cross street')
  T.check(best and count(best.layout, 'tent') == 30, 'L lot: the field (' .. tostring(best and count(best.layout, 'tent')) .. ')')
  if best then gridChecks(best.layout, 'L lot') end
end

do
  -- the organisers' lot (their point in it) against a bigger one along the road: theirs, though it holds fewer
  local st = stalls(-30, -4, 24, 2)
  for _, q in ipairs(stalls(80, -4, 48, 3)) do st[#st + 1] = q end
  local w = { roads = { road(-400, -10, 400, -10) }, stalls = st, ground = flat }
  local best = sp.generate(w, { cars = 40 })
  T.check(best and best.whole and best.rect.cx < 40, 'organisers\' lot: kept over a bigger one (' ..
    tostring(best and best.rect.cx) .. ')')
  -- their point only a guess from an address: not theirs, the bigger one
  w.pointW = 0.6
  local guess = sp.generate(w, { cars = 40 })
  T.check(guess and guess.whole and guess.rect.cx > 40, 'organisers\' lot: not on a geocoded guess (' ..
    tostring(guess and guess.rect.cx) .. ')')
  -- nor on two such guesses together
  w.hints = { { 0, 5, 0.3 }, { 10, 12, 0.3 } }
  local two = sp.generate(w, { cars = 40 })
  T.check(two and two.whole and two.rect.cx > 40, 'organisers\' lot: not on two geocoded guesses (' ..
    tostring(two and two.rect.cx) .. ')')
end

do
  -- a parc exposé on a lot: one line of cars, an aisle at a time, either side of it
  local slots = sp._slotsOf(stalls(0, 0, 20, 3), 1)
  local line = sp._parcLine(slots, { 0, -10 }, 50)
  T.check(#line == 50, 'parc line: the field placed (' .. #line .. ')')
  -- (each car's aisle in front of its nose: middles at y = -3 (20 places), 13.25 and 29.75 (40), 46 (20))
  local function aisle(s) return math.floor((s.y + s.fy * 5.5 + 3) / 16.5 + 0.5) end
  local seen, runs, last = {}, 0, nil
  for _, s in ipairs(line) do
    local a = aisle(s)
    if a ~= last then
      T.check(not seen[a], 'parc line: aisle ' .. a .. ' in one go')
      seen[a], runs, last = true, runs + 1, a
    end
  end
  T.check(runs == 2, 'parc line: two aisles for 50 (' .. runs .. ')')
  -- (along each aisle in order: no car further back than the one before, give or take its opposite number)
  local ok = true
  for q = 2, #line do
    local a, b = line[q - 1], line[q]
    if aisle(a) == aisle(b) and math.abs(b.x - a.x) > 2.6 then ok = false end
  end
  T.check(ok, 'parc line: car after car along the aisle')
  -- the whole lot's 120: every aisle once
  local all = sp._parcLine(slots, { 0, -10 }, 200)
  seen, last = {}, nil
  local once = #all == 120
  for _, s in ipairs(all) do
    local a = aisle(s)
    if a ~= last then
      if seen[a] then once = false end
      seen[a], last = true, a
    end
  end
  T.check(once, 'parc line: the whole lot, each aisle in one go (' .. #all .. ')')
  -- an aisle running north and south, far from the point, its rows a degree or so off each other: both rows filled
  -- side by side, not up one and back down the other
  local ns = {}
  for i = 0, 19 do
    local y = 300 + i * 2.5
    ns[#ns + 1] = { x = 294.5, y = y, fx = math.cos(0.02), fy = math.sin(0.02), w = 2.5 }
    ns[#ns + 1] = { x = 305.5, y = y, fx = -math.cos(-0.01), fy = -math.sin(-0.01), w = 2.5 }
  end
  local part = sp._parcLine(ns, { 300, 280 }, 10)
  local west = 0
  for _, s in ipairs(part) do if s.x < 300 then west = west + 1 end end
  T.check(west == 5, 'parc line: both rows of an aisle side by side (' .. west .. ' of 10 on the west)')
  -- a stub of an aisle by the way in passed over for a longer one
  local stub = { { x = 0, y = 0, fx = 0, fy = 1, w = 2.5 }, { x = 2.5, y = 0, fx = 0, fy = 1, w = 2.5 },
    { x = 5, y = 0, fx = 0, fy = 1, w = 2.5 } }
  for i = 0, 9 do stub[#stub + 1] = { x = 20 + i * 2.5, y = 0, fx = 0, fy = 1, w = 2.5 } end
  local sl = sp._parcLine(stub, { -5, 0 }, 10)
  local stubUsed = false
  for _, s in ipairs(sl) do if s.x <= 5 then stubUsed = true end end
  T.check(not stubUsed and #sl == 10, 'parc line: three places by the way in passed over for a longer aisle')
  -- an aisle running east and west, its rows a degree or so either side of facing north and south: one aisle
  local ew = {}
  for i = 0, 19 do
    local x = 500 + i * 2.5
    ew[#ew + 1] = { x = x, y = 200, fx = math.sin(0.02), fy = math.cos(0.02), w = 2.5 }
    ew[#ew + 1] = { x = x, y = 211, fx = math.sin(0.02), fy = -math.cos(0.02), w = 2.5 }
  end
  local ewl = sp._parcLine(ew, { 490, 205 }, 10)
  local south = 0
  for _, s in ipairs(ewl) do if s.y < 205 then south = south + 1 end end
  T.check(south == 5, 'parc line: an east-west aisle\'s rows side by side (' .. south .. ' of 10 on the south)')
  -- a place on its own across an aisle (the rest of its row taken by the way through): not used while others are free
  local across = {}
  for i = 0, 9 do across[#across + 1] = { x = i * 2.5, y = 0, fx = 0, fy = 1, w = 2.5 } end
  across[#across + 1] = { x = 5, y = 11, fx = 0, fy = -1, w = 2.5 }
  for i = 0, 9 do across[#across + 1] = { x = 40 + i * 2.5, y = 0, fx = 0, fy = 1, w = 2.5 } end
  local al = sp._parcLine(across, { -5, 5 }, 15)
  local loneUsed = false
  for _, s in ipairs(al) do if s.y == 11 then loneUsed = true end end
  T.check(not loneUsed and #al == 15, 'parc line: a place on its own across the aisle left empty')
end

-- (the game) generate run in a coroutine with a slice: it yields along the way and comes to the same park; out of a
-- coroutine, the slice set or not, it never yields
do
  local w = { roads = { road(-450, -30, 450, -30) }, stalls = stalls(-40, -22, 24, 4), ground = flat }
  local b0 = sp.generate(w, { cars = 20 })
  sp.SLICE_S = 0
  local b1 = sp.generate(w, { cars = 20 })
  local co = coroutine.create(function() return sp.generate(w, { cars = 20 }) end)
  local n, ok, b2 = 0, true, nil
  while true do
    sp.sliceFrom = os.clock()
    local okR, res = coroutine.resume(co)
    if not okR then ok = false print(res) break end
    n = n + 1
    if coroutine.status(co) == 'dead' then b2 = res break end
  end
  sp.SLICE_S = nil
  T.check(ok and n > 5 and b0 and b1 and b2, 'slices: yields along the way (' .. n .. ' resumes)')
  local function sig(b) return b.kind .. ':' .. #b.layout.items .. ':' .. string.format('%.2f', b.score) end
  T.check(b0 and b1 and b2 and sig(b0) == sig(b2) and sig(b0) == sig(b1), 'slices: the same park')
end

T.done('test_servicepark')
