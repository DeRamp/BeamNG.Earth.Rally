-- surface.lua and lineStats.shape: what the stage page and stage list draw and say about a stage
-- (docs/mockups-ui-revamp/plan.html): the organiser's Surface words, a drive's tyre samples, and the stage's shape.
local T = dofile(TESTS .. '/testlib.lua')
local S = require('earthRally/surface')
local lineStats = require('earthRally/lineStats')

-- the organiser's words
local p = S.parse('Gravel')
T.check(p and #p == 1 and p[1].kind == 'gravel' and p[1].from == 0 and p[1].to == 1, 'one word: the whole stage')
p = S.parse('asphalt')
T.check(p and p[1].kind == 'tarmac', 'asphalt is tarmac')
p = S.parse('gravel, tarmac 0-1.2 km', 6)
T.check(p and #p == 2 and p[1].kind == 'tarmac' and p[2].kind == 'gravel', 'a range: tarmac first, then gravel')
T.near(p[1].to, 0.2, 1e-9, 'the range placed on the stage (1.2 of 6 km)')
p = S.parse('gravel, tarmac 2.4-3.0 km', 6)
T.check(p and #p == 3 and p[1].kind == 'gravel' and p[2].kind == 'tarmac' and p[3].kind == 'gravel',
  'a range in the middle splits the main surface')
p = S.parse('tarmac and gravel')
T.check(p and #p == 1 and p[1].kind == 'tarmac' and p.mixed and p.mixed[1] == 'gravel',
  'two words, nothing placed: the first leads, the second kept as a mention')
T.check(S.parse('fast and flowing') == nil, 'no surface named: nil')
T.check(S.parse(nil) == nil, 'nothing: nil')

-- a drive's samples
local smp = {}
for i = 0, 99 do smp[#smp + 1] = { i / 100, i < 20 and 'tarmac' or 'gravel' } end
local d = S.fromSamples(smp)
T.check(d and #d == 2 and d[1].kind == 'tarmac' and d[2].kind == 'gravel', 'samples: tarmac then gravel')
T.near(d[1].to, 0.2, 0.021, 'samples: the change where it was')
T.check(d[1].from == 0 and d[#d].to == 1, 'samples: the parts cover the stage')
-- a 2 % bridge deck of tarmac on gravel is not a change of surface
smp = {}
for i = 0, 99 do smp[#smp + 1] = { i / 100, (i >= 50 and i < 52) and 'tarmac' or 'gravel' } end
d = S.fromSamples(smp)
T.check(d and #d == 1 and d[1].kind == 'gravel', 'a short run is folded into its neighbours')
T.check(S.fromSamples({ { 0.1, 'gravel' }, { 0.2, 'gravel' } }) == nil, 'too few samples: nothing said')
T.check(S.fromSamples({ { 0.5, 'lava' } }) == nil, 'unknown kinds are not counted')

-- the game's ground models
T.check(S.ofGround('GRAVEL') == 'gravel' and S.ofGround('asphalt') == 'tarmac' and S.ofGround('DIRT_DUSTY') == 'dirt'
  and S.ofGround('METAL') == nil, 'ground models folded to the four kinds')

-- what the menu gets: the organiser's word wins over a drive
local m = S.forMenu('tarmac', 5, { { kind = 'gravel', from = 0, to = 1 } })
T.check(m and m.main == 'tarmac' and m.source == 'organiser', 'the organiser first')
m = S.forMenu(nil, 5, { { kind = 'gravel', from = 0, to = 0.7 }, { kind = 'dirt', from = 0.7, to = 1 } })
T.check(m and m.main == 'gravel' and m.source == 'driven' and #m.parts == 2, 'then your drive')
T.check(S.forMenu(nil, 5, nil) == nil, 'neither: no surface at all')

-- the stage's shape: a 1 km line north, climbing 50 m
local pts = {}
for i = 0, 100 do pts[#pts + 1] = { 47 + i * 0.00008993, -122, 100 + i * 0.5 } end
local sh = lineStats.shape(pts, { controls = {} }, 11)
T.check(sh and #sh.x == 11 and #sh.y == 11 and sh.z and #sh.z == 11, 'shape: the samples asked for')
T.near(sh.lengthM, 1000, 2, 'shape: the stage length')
T.check(sh.x[1] == 0 and sh.y[1] == 0, 'shape: from the start')
T.near(sh.y[11], 1000, 2, 'shape: north is +y')
T.near(sh.z[11] - sh.z[1], 50, 0.2, 'shape: the climb')
-- a line with no heights: no z, never a made-up profile
local flat = {}
for i, q in ipairs(pts) do flat[i] = { q[1], q[2] } end
sh = lineStats.shape(flat, nil, 11)
T.check(sh and sh.z == nil, 'shape: no heights, no z')
T.check(lineStats.shape({ pts[1] }, nil) == nil, 'shape: one point is nothing to draw')
-- the stage between its controls only
sh = lineStats.shape(pts, { controls = { start = { lat = pts[21][1], lon = -122 }, ff = { lat = pts[81][1], lon = -122 } } }, 5)
T.near(sh.lengthM, 600, 3, 'shape: start control to flying finish')

-- (review fixes)
-- a gap in the samples splits between its two sides
smp = {}
for i = 0, 29 do smp[#smp + 1] = { i / 100, 'gravel' } end
for i = 70, 99 do smp[#smp + 1] = { i / 100, 'tarmac' } end
d = S.fromSamples(smp)
T.check(d and #d == 2, 'a gap: two parts')
T.near(d[1].to, 0.5, 0.03, 'a gap: the change in its middle, not at its far side')
-- the kind named first leads, even on a tie
m = S.forMenu('gravel, tarmac 0-5 km', 10, nil)
T.check(m and m.main == 'gravel', 'a tie: the first kind named leads')
-- a range with no length to place it on is a mention, not the main surface
p = S.parse('tarmac 0-1.2 km, gravel')
T.check(p and p[1].kind == 'gravel' and #p == 1 and p.mixed and p.mixed[1] == 'tarmac', 'no length: the range is a mention')
p = S.parse('tarmac 0-1.2 km')
T.check(p and p[1].kind == 'tarmac', 'no length, only a range: its kind still read')
-- a line with one point missing its height still has a profile
local holed = {}
for i, q in ipairs(pts) do holed[i] = { q[1], q[2], i ~= 50 and q[3] or nil } end
sh = lineStats.shape(holed, nil, 11)
T.check(sh and sh.z and #sh.z == 11, 'shape: a point with no height does not drop the profile')

T.done('test_surface')
