-- earthRally/carShape: a still copy of the player's rally car for the service parks -- its outside only (body,
-- glass, lights, wheels and tyres; no cabin, engine or running gear), written as a model file once a session and
-- put down as a plain object (no physics), so a park can stand a few rally cars round it for the cost of a prop.
--
-- The car's meshes come from what the game draws for it (GPUMesh.bng_getGPUMesh, as the game's own car exporter,
-- util/export.lua, reads them): one vertex buffer for the whole car, each jbeam mesh an index range of it with its
-- material. The meshes kept are picked by name; their triangles are turned into the car's own frame (front -Y, up +Z,
-- left +X, centred, wheels on z = 0) and written as a COLLADA file the game loads like any other shape. The
-- materials keep the game's names, so the copy wears the car's own materials.
--
-- Taken once a session, at the rally's start or a stage's load (a car with little damage: a dented copy would stand
-- in every park), and written a frame's share at a time. Anything missing or failing: no shape, and the park puts
-- down real (frozen) cars as before.
local M = {}

local logTag = 'earthRally'
local floor, min, max, sqrt, abs = math.floor, math.min, math.max, math.sqrt, math.abs
local fmt, concat = string.format, table.concat

M.VERSION = 1
M.DIR = '/temp/earthRally/parkcars/'
M.SLICE_S = 0.005           -- the writing's share of a frame
M.MAX_VERTS = 60000         -- a model's mesh this many vertices at most (kept within 16-bit sizes)
M.MAX_DAMAGE = 500          -- the car taken only with less damage than this (the game's damage figure)
M.FLIP_V = true             -- the drawn UVs start top left, COLLADA's bottom left
M.PRELOAD_NAME = 'earthRally_parkCarShape'

-- Meshes left out, by any word of their name: the cabin, what is under the bonnet and under the car, and the crew.
M.SKIP = {
  'interior', 'seat', 'seats', 'cage', 'rollcage', 'dash', 'dashboard', 'gauge', 'steer', 'pedal', 'shifter',
  'handbrake', 'harness', 'belt',
  'carpet', 'headliner', 'console', 'glovebox', 'sunvisor', 'visor', 'rearview', 'speaker', 'airbag', 'driver',
  'codriver', 'navigator', 'helmet', 'tripmeter', 'extinguisher', 'cabin', 'doorpanel', 'doorcard',
  'engine', 'intake', 'exhaust', 'header', 'radiator', 'intercooler', 'turbo', 'airbox', 'battery', 'fueltank',
  'tank', 'transmission', 'gearbox', 'transfer', 'diff', 'driveshaft', 'halfshaft', 'axle', 'subframe',
  'suspension', 'strut', 'shock', 'spring', 'coilover', 'swaybar', 'sway', 'arm', 'link', 'knuckle', 'hub',
  'wheelhub', 'brake', 'rotor', 'caliper', 'disc', 'pad', 'brakepad', 'tierod', 'rack', 'leaf', 'trailingarm',
  'underbody', 'skidplate', 'heatshield', 'oilpan', 'pulley', 'belt', 'alternator', 'pump', 'injector',
}
-- ... but these, which start like one of those
M.KEEP = { 'brakelight', 'brakelights', 'headerlight' }
local skipSet, keepSet = {}, {}
for _, w in ipairs(M.SKIP) do skipSet[w] = true end
for _, w in ipairs(M.KEEP) do keepSet[w] = true end

------------------------------------------------------------------------------------------ pure

-- Whether a mesh is part of the car's outside, by its name's words (split at _ - . space and digits).
function M.exterior(name)
  if type(name) ~= 'string' or name == '' then return false end
  local s = name:lower()
  for w in s:gmatch('[a-z]+') do
    if skipSet[w] then return false end
    -- (a word with more glued on: steering, seatbelt; not a light: brakelight)
    if not keepSet[w] then
      for k in pairs(skipSet) do
        if #k >= 5 and #w > #k and w:sub(1, #k) == k then return false end
      end
    end
  end
  return true
end

-- A cheap hash of a string (FNV-1a, 32 bits), as 8 hex digits.
function M.hash(s)
  local bit = rawget(_G, 'bit') or require('bit')
  local h = 0x811c9dc5
  for i = 1, #s do
    h = bit.bxor(h, s:byte(i))
    h = bit.tobit(h * 0x01000193 % 0x100000000)
  end
  return bit.tohex(h)
end

local function xml(s)
  return (tostring(s):gsub('&', '&amp;'):gsub('<', '&lt;'):gsub('>', '&gt;'):gsub('"', '&quot;'))
end

-- A turn of v by the quaternion q = {x, y, z, w}.
local function qrot(q, x, y, z)
  local qx, qy, qz, qw = q[1], q[2], q[3], q[4]
  local tx, ty, tz = 2 * (qy * z - qz * y), 2 * (qz * x - qx * z), 2 * (qx * y - qy * x)
  return x + qw * tx + (qy * tz - qz * ty), y + qw * ty + (qz * tx - qx * tz), z + qw * tz + (qx * ty - qy * tx)
end
M._qrot = qrot

-- The turn from the drawn mesh's space into the car's own frame (x left, y back, z up), from the car's pose:
-- pos, q (its object's rotation), fwd, up (its heading). The drawn positions are in the object's space -- or, if
-- they sit round the car's place in the world already, in the world's: told apart by where their middle is.
-- Returns a function (x, y, z, isNormal) -> x, y, z.
function M.frame(pose, mid)
  local p, q = pose.pos, pose.q or { 0, 0, 0, 1 }
  local fx, fy, fz = pose.fwd[1], pose.fwd[2], pose.fwd[3]
  local ux, uy, uz = pose.up[1], pose.up[2], pose.up[3]
  -- (the heading made square: up kept, forward made level to it)
  local d = fx * ux + fy * uy + fz * uz
  fx, fy, fz = fx - d * ux, fy - d * uy, fz - d * uz
  local l = sqrt(fx * fx + fy * fy + fz * fz)
  if l < 1e-6 then fx, fy, fz, l = 0, -1, 0, 1 end
  fx, fy, fz = fx / l, fy / l, fz / l
  -- left = up x forward
  local lx, ly, lz = uy * fz - uz * fy, uz * fx - ux * fz, ux * fy - uy * fx
  local world = false
  if mid then
    local dm = sqrt((mid[1] - p[1]) ^ 2 + (mid[2] - p[2]) ^ 2 + (mid[3] - p[3]) ^ 2)
    local dp = sqrt(p[1] ^ 2 + p[2] ^ 2 + p[3] ^ 2)
    world = dm < 15 and dp > 30
  end
  return function(x, y, z, normal)
    local wx, wy, wz = x, y, z
    if not world then wx, wy, wz = qrot(q, x, y, z) end
    return wx * lx + wy * ly + wz * lz, -(wx * fx + wy * fy + wz * fz), wx * ux + wy * uy + wz * uz
  end, world
end

-- The kept meshes' triangles by material: { { mat = id, ranges = { {start, count}, ... } }, ... } in the order
-- the materials are first met; and the names of the meshes left out (for the log).
function M.pick(meshes)
  local byMat, order, left = {}, {}, {}
  for _, m in ipairs(meshes) do
    if M.exterior(m.name) then
      for _, pr in ipairs(m.prims or {}) do
        local g = byMat[pr.mat]
        if not g then
          g = { mat = pr.mat, ranges = {} }
          byMat[pr.mat] = g
          order[#order + 1] = g
        end
        g.ranges[#g.ranges + 1] = { pr.start, pr.count }
      end
    else
      left[#left + 1] = m.name
    end
  end
  return order, left
end

-- The model file from the car's mesh data (d) -- d.nv, d.pos (x, y, z per vertex, from 0), d.nrm, d.uv1, d.uv2
-- (may be nil), d.idx (from 0), d.meshes ({ name, prims = { {start, count, mat} } }), d.matName (id -> name) --
-- and its pose. tick(): called now and then (the coroutine's slicing). Returns the text and a summary, or nil, why.
function M.build(d, pose, tick)
  tick = tick or function() end
  local groups, left = M.pick(d.meshes)
  if #groups == 0 then return nil, 'no outside meshes' end
  local pos, nrm, uv1, uv2, idx = d.pos, d.nrm, d.uv1, d.uv2, d.idx
  local nv = d.nv
  -- (the kept vertices' middle in the mesh's space: tells object space from world space)
  local sx, sy, sz, sn = 0, 0, 0, 0
  for _, g in ipairs(groups) do
    for _, r in ipairs(g.ranges) do
      for j = r[1], r[1] + r[2] - 1, 7 do
        local v = idx[j]
        if v and v >= 0 and v < nv then
          sx, sy, sz, sn = sx + pos[v * 3], sy + pos[v * 3 + 1], sz + pos[v * 3 + 2], sn + 1
        end
      end
      tick()
    end
  end
  if sn == 0 then return nil, 'no vertices' end
  local T = M.frame(pose, { sx / sn, sy / sn, sz / sn })
  -- the triangles into chunks of at most MAX_VERTS vertices, each with its own numbering
  local chunks, cur = {}, nil
  local function newChunk()
    cur = { map = {}, verts = {}, tris = {}, order = {} }
    chunks[#chunks + 1] = cur
  end
  newChunk()
  local nTris = 0
  for _, g in ipairs(groups) do
    for _, r in ipairs(g.ranges) do
      local j, last = r[1], r[1] + r[2] - 1
      while j + 2 <= last do
        local a, b, c = idx[j], idx[j + 1], idx[j + 2]
        j = j + 3
        if a and b and c and a < nv and b < nv and c < nv and a >= 0 and b >= 0 and c >= 0 then
          local need = (cur.map[a] and 0 or 1) + (cur.map[b] and 0 or 1) + (cur.map[c] and 0 or 1)
          if #cur.verts + need > M.MAX_VERTS then newChunk() end
          local t = cur.tris[g.mat]
          if not t then
            t = {}
            cur.tris[g.mat] = t
            cur.order[#cur.order + 1] = g.mat
          end
          for _, v in ipairs({ a, b, c }) do
            local k = cur.map[v]
            if not k then
              k = #cur.verts
              cur.verts[k + 1] = v
              cur.map[v] = k
            end
            t[#t + 1] = k
          end
          nTris = nTris + 1
        end
        if j % 3000 < 3 then tick() end
      end
    end
  end
  if nTris == 0 then return nil, 'no triangles' end
  -- the box round the kept vertices in the car's frame: centred on x and y, its bottom (the tyres) on z = 0
  local x0, y0, z0, x1, y1, z1 = 1e9, 1e9, 1e9, -1e9, -1e9, -1e9
  local nOut = 0
  for _, ch in ipairs(chunks) do
    local tp = {}
    for i, v in ipairs(ch.verts) do
      local x, y, z = T(pos[v * 3], pos[v * 3 + 1], pos[v * 3 + 2])
      tp[i] = { x, y, z }
      x0, y0, z0, x1, y1, z1 = min(x0, x), min(y0, y), min(z0, z), max(x1, x), max(y1, y), max(z1, z)
      if i % 4000 == 0 then tick() end
    end
    ch.tp = tp
    nOut = nOut + #ch.verts
  end
  local cx, cy = (x0 + x1) / 2, (y0 + y1) / 2
  -- the text
  local out = {}
  local function w(s) out[#out + 1] = s end
  w('<?xml version="1.0" encoding="utf-8"?>\n')
  w('<COLLADA xmlns="http://www.collada.org/2005/11/COLLADASchema" version="1.4.1">\n')
  w('<asset><unit name="meter" meter="1"/><up_axis>Z_UP</up_axis></asset>\n')
  local mats, matOrder = {}, {}
  for _, g in ipairs(groups) do
    if not mats[g.mat] then
      local name = d.matName[g.mat] or ('earthRally_carMat_' .. tostring(g.mat))
      mats[g.mat] = { id = 'm' .. (#matOrder + 1) .. 'mat', name = name }
      matOrder[#matOrder + 1] = g.mat
    end
  end
  w('<library_effects>\n')
  for _, m in ipairs(matOrder) do
    w(fmt('<effect id="%s-fx"><profile_COMMON><technique sid="common"><lambert><diffuse><color>0.8 0.8 0.8 1'
      .. '</color></diffuse></lambert></technique></profile_COMMON></effect>\n', mats[m].id))
  end
  w('</library_effects>\n<library_materials>\n')
  for _, m in ipairs(matOrder) do
    w(fmt('<material id="%s" name="%s"><instance_effect url="#%s-fx"/></material>\n', mats[m].id,
      xml(mats[m].name), mats[m].id))
  end
  w('</library_materials>\n<library_geometries>\n')
  local letters = 'abcdefghijklmnopqrstuvwxyz'
  local function cname(i)
    local s, n = '', i
    repeat
      local r = (n - 1) % 26
      s = letters:sub(r + 1, r + 1) .. s
      n = floor((n - 1) / 26)
    until n == 0
    return 'car' .. s       -- (no digits at the end: the game reads a number there as a detail size)
  end
  local hasUv2 = uv2 ~= nil
  for ci, ch in ipairs(chunks) do
    local id = cname(ci)
    local n = #ch.verts
    w(fmt('<geometry id="%s-mesh" name="%s"><mesh>\n', id, id))
    -- positions
    w(fmt('<source id="%s-pos"><float_array id="%s-pos-a" count="%d">', id, id, n * 3))
    local buf = {}
    for i = 1, n do
      local p = ch.tp[i]
      buf[i] = fmt('%.4f %.4f %.4f', p[1] - cx, p[2] - cy, p[3] - z0)
      if i % 3000 == 0 then tick() end
    end
    w(concat(buf, ' '))
    w(fmt('</float_array><technique_common><accessor source="#%s-pos-a" count="%d" stride="3"><param name="X" '
      .. 'type="float"/><param name="Y" type="float"/><param name="Z" type="float"/></accessor></technique_common>'
      .. '</source>\n', id, n))
    -- normals
    w(fmt('<source id="%s-nrm"><float_array id="%s-nrm-a" count="%d">', id, id, n * 3))
    buf = {}
    for i, v in ipairs(ch.verts) do
      local x, y, z = 0, 0, 1
      if nrm then x, y, z = T(nrm[v * 3], nrm[v * 3 + 1], nrm[v * 3 + 2], true) end
      buf[i] = fmt('%.3f %.3f %.3f', x, y, z)
      if i % 3000 == 0 then tick() end
    end
    w(concat(buf, ' '))
    w(fmt('</float_array><technique_common><accessor source="#%s-nrm-a" count="%d" stride="3"><param name="X" '
      .. 'type="float"/><param name="Y" type="float"/><param name="Z" type="float"/></accessor></technique_common>'
      .. '</source>\n', id, n))
    -- texture coordinates
    for set, uv in ipairs({ uv1, hasUv2 and uv2 or nil }) do
      w(fmt('<source id="%s-uv%d"><float_array id="%s-uv%d-a" count="%d">', id, set, id, set, n * 2))
      buf = {}
      for i, v in ipairs(ch.verts) do
        local s, t = 0, 0
        if uv then s, t = uv[v * 2], uv[v * 2 + 1] end
        if M.FLIP_V then t = 1 - t end
        buf[i] = fmt('%.5f %.5f', s, t)
        if i % 3000 == 0 then tick() end
      end
      w(concat(buf, ' '))
      w(fmt('</float_array><technique_common><accessor source="#%s-uv%d-a" count="%d" stride="2"><param name="S" '
        .. 'type="float"/><param name="T" type="float"/></accessor></technique_common></source>\n', id, set, n))
    end
    w(fmt('<vertices id="%s-vtx"><input semantic="POSITION" source="#%s-pos"/></vertices>\n', id, id))
    for _, m in ipairs(ch.order) do
      local t = ch.tris[m]
      w(fmt('<triangles material="%s" count="%d"><input semantic="VERTEX" source="#%s-vtx" offset="0"/>'
        .. '<input semantic="NORMAL" source="#%s-nrm" offset="0"/><input semantic="TEXCOORD" source="#%s-uv1" '
        .. 'offset="0" set="0"/>', mats[m].id, #t / 3, id, id, id))
      if hasUv2 then w(fmt('<input semantic="TEXCOORD" source="#%s-uv2" offset="0" set="1"/>', id)) end
      w('<p>')
      w(concat(t, ' '))
      w('</p></triangles>\n')
      tick()
    end
    w('</mesh></geometry>\n')
  end
  w('</library_geometries>\n<library_visual_scenes><visual_scene id="Scene" name="Scene">\n')
  for ci, ch in ipairs(chunks) do
    local id = cname(ci)
    w(fmt('<node id="%s" name="%s" type="NODE"><matrix sid="transform">1 0 0 0 0 1 0 0 0 0 1 0 0 0 0 1</matrix>'
      .. '<instance_geometry url="#%s-mesh" name="%s"><bind_material><technique_common>', id, id, id, id))
    for _, m in ipairs(ch.order) do
      w(fmt('<instance_material symbol="%s" target="#%s"><bind_vertex_input semantic="UVMap" '
        .. 'input_semantic="TEXCOORD" input_set="0"/></instance_material>', mats[m].id, mats[m].id))
    end
    w('</technique_common></bind_material></instance_geometry></node>\n')
  end
  w('</visual_scene></library_visual_scenes>\n<scene><instance_visual_scene url="#Scene"/></scene>\n</COLLADA>\n')
  return concat(out), { tris = nTris, verts = nOut, chunks = #chunks, mats = #matOrder, left = left,
    size = { x1 - x0, y1 - y0, z1 - z0 } }
end

------------------------------------------------------------------------------------------ the game

local S = { shapes = {}, job = nil }   -- shapes: key -> path, this session's; job: the one being written

-- (the car's key: its model and parts; the file is named by it)
local function keyOf(veh)
  local model = veh.getJBeamFilename and veh:getJBeamFilename() or veh.JBeam or 'car'
  local cfg = veh.partConfig
  if type(cfg) ~= 'string' then cfg = tostring(cfg) end
  return tostring(model), M.hash(tostring(model) .. '|' .. cfg .. '|' .. M.VERSION)
end

local function damageOf(veh)
  local map = rawget(_G, 'map')
  local o = map and map.objects and map.objects[veh:getID()]
  return o and tonumber(o.damage) or 0
end

-- The car's mesh data now, copied out of the game's (all in this frame).
local function capture(veh)
  local G = rawget(_G, 'GPUMesh')
  local ffi = require('ffi')
  if not (G and G.bng_getGPUMesh) then return nil, 'the game cannot hand over the car\'s meshes' end
  local mi = G.bng_getGPUMesh(veh:getID())
  if not mi then return nil, 'no meshes for the car' end
  local d = { nv = tonumber(mi.verticesCount) or 0, meshes = {}, matName = {} }
  if d.nv <= 0 then return nil, 'the car has no vertices' end
  d.pos = ffi.new('float[?]', d.nv * 3)
  if not mi:verticesGet(d.pos) then return nil, 'the vertices could not be read' end
  local ni = tonumber(mi.indicesCount) or 0
  d.idx = ffi.new('unsigned int[?]', ni)
  if not mi:indicesGet(d.idx) then return nil, 'the indices could not be read' end
  if (tonumber(mi.normalsCount) or 0) == d.nv then
    d.nrm = ffi.new('float[?]', d.nv * 3)
    if not mi:normalsGet(d.nrm) then d.nrm = nil end
  end
  if (tonumber(mi.uv1Count) or 0) == d.nv then
    d.uv1 = ffi.new('float[?]', d.nv * 2)
    if not mi:uv1Get(d.uv1) then d.uv1 = nil end
  end
  if (tonumber(mi.uv2Count) or 0) == d.nv then
    d.uv2 = ffi.new('float[?]', d.nv * 2)
    if not mi:uv2Get(d.uv2) then d.uv2 = nil end
  end
  -- (the indices as numbers past the buffer's end read as nothing)
  local idx = d.idx
  d.idx = setmetatable({}, { __index = function(_, j) if j >= 0 and j < ni then return tonumber(idx[j]) end end })
  for i = 0, (tonumber(mi.flexmeshesCount) or 0) - 1 do
    local fm = mi:flexmeshes(i)
    local n = tonumber(fm.primitivesCount) or 0
    local raw = fm.meshName
    local m = { name = type(raw) == 'string' and raw or (raw ~= nil and ffi.string(raw)) or '', prims = {} }
    if n > 0 then
      local prs = ffi.new('gpuPrimitive_t[?]', n)
      if fm:primitivesGet(prs) then
        for k = 0, n - 1 do
          m.prims[#m.prims + 1] = { start = tonumber(prs[k].startIndex), count = tonumber(prs[k].indexCount),
            mat = tonumber(prs[k].materialId) }
        end
      end
    end
    d.meshes[#d.meshes + 1] = m
  end
  local names = veh.getMaterialNames and veh:getMaterialNames()
  if type(names) == 'table' then
    for id, name in pairs(names) do if type(id) == 'number' then d.matName[id - 1] = tostring(name) end end
  end
  local p, q = veh:getPosition(), veh:getRotation()
  local f, u = veh:getDirectionVector(), veh:getDirectionVectorUp()
  local pose = { pos = { p.x, p.y, p.z }, q = q and { q.x, q.y, q.z, q.w } or nil,
    fwd = { f.x, f.y, f.z }, up = { u.x, u.y, u.z } }
  return d, pose
end

-- (the shape loaded once, out of sight, so the park's first copy does not stall the game)
local function preload(path)
  local old = scenetree.findObject(M.PRELOAD_NAME)
  if old then pcall(function() old:delete() end) end
  local o = createObject('TSStatic')
  o:setField('shapeName', 0, path)
  o:setField('collisionType', 0, 'None')
  o:setField('decalType', 0, 'None')
  o.canSave = false
  o:setPosRot(0, 0, -5000, 0, 0, 0, 1)
  o:registerObject(M.PRELOAD_NAME)
  pcall(function() o:setHidden(true) end)
  scenetree.MissionGroup:addObject(o)
end

-- The player's car taken now, if it has not been this session and is not damaged (the rally's start, a stage's load).
function M.prepare()
  if S.job then return end
  local veh = getPlayerVehicle and getPlayerVehicle(0)
  if not veh then return end
  local model, key = keyOf(veh)
  if S.shapes[key] ~= nil then return end
  if damageOf(veh) > M.MAX_DAMAGE then return end
  local ok, d, pose = pcall(capture, veh)
  if not (ok and d) then
    log('W', logTag, 'park cars: the car could not be copied (' .. tostring(ok and pose or d) .. '), real cars instead')
    S.shapes[key] = false
    return
  end
  local path = M.DIR .. model .. '_' .. key .. '.dae'
  local t0 = os.clock()
  S.job = { key = key, path = path, from = t0, co = coroutine.create(function()
    local sliceFrom = os.clock()
    local n = 0
    local function tick()
      n = n + 1
      if n % 8 ~= 0 then return end
      if os.clock() - sliceFrom >= M.SLICE_S then
        coroutine.yield()
        sliceFrom = os.clock()
      end
    end
    return M.build(d, pose, tick)
  end) }
end

-- Every frame (rallyRun.update): the file written a share at a time.
function M.update()
  local j = S.job
  if not j then return end
  j.frames = (j.frames or 0) + 1
  local ok, text, info = coroutine.resume(j.co)
  if coroutine.status(j.co) ~= 'dead' then return end
  S.job = nil
  if not (ok and text) then
    log('W', logTag, 'park cars: the copy could not be made (' .. tostring(ok and info or text)
      .. '), real cars instead')
    S.shapes[j.key] = false
    return
  end
  local okW = pcall(function()
    if FS and not FS:directoryExists(M.DIR) then FS:directoryCreate(M.DIR, true) end
    writeFile(j.path, text)
  end)
  if not okW then
    log('W', logTag, 'park cars: the copy could not be written, real cars instead')
    S.shapes[j.key] = false
    return
  end
  S.shapes[j.key] = j.path
  pcall(preload, j.path)
  log('I', logTag, string.format('park cars: copied the car (%d triangles, %d vertices, %d materials, %.1f x %.1f x '
    .. '%.1f m, %d meshes left out) over %d frames', info.tris, info.verts, info.mats, info.size[1], info.size[2],
    info.size[3], #info.left, j.frames))
end

-- The shape for the player's car's copies, or nil (none yet, or none to be had: real cars then).
function M.path()
  local veh = getPlayerVehicle and getPlayerVehicle(0)
  if not veh then return nil end
  local _, key = keyOf(veh)
  return S.shapes[key] or nil
end

function M.busy() return S.job ~= nil end

-- (a mission's end or a Lua reload: the hidden copy taken away; the files stay for the session's next takes)
function M.clear()
  S.job = nil
  local o = scenetree and scenetree.findObject and scenetree.findObject(M.PRELOAD_NAME)
  if o then pcall(function() o:delete() end) end
end

M._state = function() return S end
M._capture = capture
return M
