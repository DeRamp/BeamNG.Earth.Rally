-- The parks' still copies of the player's car (earthRally/carShape): which meshes count as the outside, the turn
-- into the car's own frame (object space or world space), and the model file written from a small stand-in car.
local T = dofile(TESTS .. '/testlib.lua')
function log() end

local cs = require('earthRally/carShape')

-- the outside, by mesh names
T.check(cs.exterior('pessima_door_FL'), 'a door is outside')
T.check(cs.exterior('wheel_17d_15x6_alt') and cs.exterior('tire_R_225_45_17_rally'), 'wheels and tyres')
T.check(cs.exterior('pessima_headlight_L') and cs.exterior('pessima_brakelight_R'), 'lights, a brake light too')
T.check(cs.exterior('pessima_hubcap_FL'), 'a hub cap')
T.check(not cs.exterior('pessima_dash_rally'), 'no dash')
T.check(not cs.exterior('pessima_seat_FL') and not cs.exterior('rollcage_pessima'), 'no seat, no cage')
T.check(not cs.exterior('pessima_steering_wheel'), 'no steering wheel (steer + ing)')
T.check(not cs.exterior('brakedisc_F') and not cs.exterior('pessima_brake_caliper'), 'no brakes')
T.check(not cs.exterior('engine_i4_1.8') and not cs.exterior('pessima_exhaust_rally'), 'no engine or exhaust')
T.check(not cs.exterior('pessima_strut_F') and not cs.exterior('pessima_coilover_R'), 'no suspension')
T.check(not cs.exterior('') and not cs.exterior(nil), 'no name: left out')

T.check(cs.hash('abc') == cs.hash('abc') and cs.hash('abc') ~= cs.hash('abd') and #cs.hash('x') == 8, 'hash')

-- the frame: a car facing east (fwd +X), up +Z, its object turned to match, at (1000, 2000, 50)
local h = -math.pi / 2       -- (-Y turned to +X: a turn of +90 deg about z)
h = math.pi / 2
local q = { 0, 0, math.sin(h / 2), math.cos(h / 2) }
local x, y, z = cs._qrot(q, 0, -1, 0)
T.near(x, 1, 1e-9, 'qrot: -Y to +X (x)')
T.near(y, 0, 1e-9, 'qrot: -Y to +X (y)')
local pose = { pos = { 1000, 2000, 50 }, q = q, fwd = { 1, 0, 0 }, up = { 0, 0, 1 } }
-- (object space: the car's front at y = -2 in its own space)
local F = cs.frame(pose, { 0, 0, 0.5 })
x, y, z = F(0, -2, 0.5)
T.near(y, -2, 1e-9, 'object space: the front stays -Y')
T.near(x, 0, 1e-9, 'object space: on the middle line')
x, y, z = F(1, 0, 0)        -- (the car's left, +X in its own space)
T.near(x, 1, 1e-9, 'object space: left stays +X')
-- (world space: the front 2 m east of the car's place)
local W, world = cs.frame(pose, { 1000, 2000, 50.5 })
T.check(world, 'world space told from the middle of the vertices')
x, y, z = W(2, 0, 0)
T.near(y, -2, 1e-9, 'world space: 2 m ahead is -Y')
x, y, z = W(0, 1, 0)        -- (north, to the left of a car facing east)
T.near(x, 1, 1e-9, 'world space: its left is +X')
-- (an object not turned while the car faces east: the vertices world-oriented round the object's origin)
local F2 = cs.frame({ pos = { 1000, 2000, 50 }, q = { 0, 0, 0, 1 }, fwd = { 1, 0, 0 }, up = { 0, 0, 1 } }, { 0, 0, 0 })
x, y, z = F2(2, 0, 0)
T.near(y, -2, 1e-9, 'an unturned object: the heading still decides the front')

-- a stand-in car: a body box (two triangles on top), a seat (left out), a wheel (two triangles), in object space,
-- not turned, the car facing -Y; its lowest point at z = 0.3 (the wheel's bottom)
local verts = {
  { -1, -2, 1.4 }, { 1, -2, 1.4 }, { 1, 2, 1.4 }, { -1, 2, 1.0 },      -- body 0..3
  { 0, 0, 0.8 }, { 0.2, 0, 0.8 }, { 0, 0.2, 0.8 },                    -- seat 4..6
  { 0.8, -1.3, 0.3 }, { 0.8, -1.0, 0.6 }, { 0.8, -1.6, 0.6 }, { 0.8, -1.3, 0.9 },   -- wheel 7..10
}
local d = { nv = #verts, pos = {}, nrm = {}, uv1 = {}, idx = {}, matName = { [0] = 'pessima_main', [1] = 'seat',
  [2] = 'tire' } }
for i, v in ipairs(verts) do
  local k = i - 1
  d.pos[k * 3], d.pos[k * 3 + 1], d.pos[k * 3 + 2] = v[1], v[2], v[3]
  d.nrm[k * 3], d.nrm[k * 3 + 1], d.nrm[k * 3 + 2] = 0, 0, 1
  d.uv1[k * 2], d.uv1[k * 2 + 1] = 0.25, 0.1
end
local tris = { 0, 1, 2, 0, 2, 3, 4, 5, 6, 7, 8, 9, 8, 10, 9 }
for i, v in ipairs(tris) do d.idx[i - 1] = v end
d.meshes = {
  { name = 'pessima_body', prims = { { start = 0, count = 6, mat = 0 } } },
  { name = 'pessima_seat_FL', prims = { { start = 6, count = 3, mat = 1 } } },
  { name = 'wheel_FR', prims = { { start = 9, count = 6, mat = 2 } } },
}
local still = { pos = { 0, 0, 0 }, q = { 0, 0, 0, 1 }, fwd = { 0, -1, 0 }, up = { 0, 0, 1 } }
local text, info = cs.build(d, still)
T.check(text and info.tris == 4, 'four triangles kept (the seat left out): ' .. tostring(info and info.tris))
T.check(info.verts == 8 and info.mats == 2 and info.chunks == 1, 'eight vertices, two materials, one mesh')
T.check(#info.left == 1 and info.left[1] == 'pessima_seat_FL', 'the seat named as left out')
T.check(text:find('name="pessima_main"', 1, true) and text:find('name="tire"', 1, true)
  and not text:find('name="seat"', 1, true), 'the game\'s material names kept')
T.check(text:find('<triangles material="m1mat" count="2">', 1, true)
  and text:find('<triangles material="m2mat" count="2">', 1, true), 'a triangle list per material')
-- (the positions centred on x and y, the bottom on 0)
local fa = text:match('<float_array id="cara%-pos%-a" count="24">([^<]*)')
local xs, ys, zs = {}, {}, {}
local n = 0
for a, b, c in fa:gmatch('(%S+) (%S+) (%S+)') do
  n = n + 1
  xs[n], ys[n], zs[n] = tonumber(a), tonumber(b), tonumber(c)
end
local function lo(t) local m = 1e9 for _, v in ipairs(t) do m = math.min(m, v) end return m end
local function hi(t) local m = -1e9 for _, v in ipairs(t) do m = math.max(m, v) end return m end
T.check(n == 8, 'eight positions written')
T.near(lo(zs), 0, 1e-6, 'the wheels on z = 0')
T.near(hi(zs), 1.1, 1e-4, 'the roof 1.1 m up')
T.near(lo(xs) + hi(xs), 0, 1e-4, 'centred across')
T.near(lo(ys) + hi(ys), 0, 1e-4, 'centred along')
T.check(text:find('0.25000 0.90000', 1, true), 'UVs turned to start bottom left')
T.check(text:find('<node id="cara" name="cara"', 1, true), 'a node with no digits at its name\'s end')
T.check(not text:find('nan', 1, true) and not text:find('inf', 1, true), 'no bad numbers')

-- (bad indices: skipped, not written)
d.idx[13] = 99
text, info = cs.build(d, still)
T.check(info.tris == 3, 'a triangle with an index past the end left out')
d.idx[13] = 10

-- (more vertices than a mesh holds: split)
cs.MAX_VERTS = 5
text, info = cs.build(d, still)
T.check(info.chunks == 2 and text:find('<node id="carb"', 1, true), 'split into two meshes: ' .. info.chunks)
cs.MAX_VERTS = 60000

-- (nothing outside)
local only = { nv = d.nv, pos = d.pos, idx = d.idx, matName = d.matName,
  meshes = { d.meshes[2] } }
local none, why = cs.build(only, still)
T.check(none == nil and why == 'no outside meshes', 'only a seat: no shape')

-- (written in slices: the same file)
local slices = 0
local co = coroutine.create(function() return cs.build(d, still, function() coroutine.yield() end) end)
local ok, t2
repeat
  ok, t2 = coroutine.resume(co)
  slices = slices + 1
until coroutine.status(co) == 'dead'
T.check(ok and t2 == cs.build(d, still) and slices > 2, 'sliced: the same file (' .. slices .. ' slices)')

-- the game side: a failing capture leaves no shape (real cars then)
getPlayerVehicle = function() return { getID = function() return 1 end, getJBeamFilename = function() return 'p' end,
  partConfig = 'x' } end
GPUMesh = nil
cs.prepare()
T.check(cs.path() == nil and not cs.busy(), 'no mesh access: no shape, nothing in work')

T.done('test_carshape')
