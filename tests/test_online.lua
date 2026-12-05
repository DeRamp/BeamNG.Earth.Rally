-- online.lua: the online board's client, against a fake companion socket (no game, no network).
local T = dofile(TESTS .. '/testlib.lua')
local O = require('earthRally/online')
O._jsonEncode, O._jsonDecode = T.jsonEncode, T.jsonDecode

------------------------------------------------------------------------------------------ pure parts
local d = O.stageDesc('Test Rally', 'Alpha', { 60.1, 25.2 }, { 60.2, 25.3 }, 10012.4)
T.check(d and d.name == 'Alpha' and d.rally == 'Test Rally' and d.start[1] == 60.1 and d.finish[2] == 25.3 and
  d.lengthM == 10012, 'a stage described')
T.check(O.stageDesc('R', 'S', nil, { 1, 2 }, 100) == nil, 'no line: no description')
T.check(O.descKey(d, 'stock') ~= O.descKey(d, 'open'), 'a key per board')

local official = { model = { Source = 'BeamNG - Official', Brand = 'Ibishu', Name = 'Covet' },
  configs = { Source = 'BeamNG - Official', Name = 'Covet Rally' }, current = { pc_file = 'vehicles/covet/rally.pc' } }
T.check(O.boardFor(official) == 'stock', "the game's own car as it comes: stock")
T.check(O.boardFor({ model = official.model, configs = { Source = 'Custom' }, current = official.current }) == 'open', 'a saved tune: open')
T.check(O.boardFor({ model = { Source = 'Mod' }, configs = { Source = 'Mod' }, current = official.current }) == 'open', 'a mod car: open')
T.check(O.boardFor({ model = official.model, configs = official.configs, current = { pc_file = '{"parts":{}}' } }) == 'open',
  'parts changed and not saved: open')
-- (#75) labels that do not say official, but the preset loaded from the game's own files: stock
local game = [[C:\Program Files (x86)\Steam\steamapps\common\BeamNG.drive\]]
local fromGame = function() return 'c:/program files (x86)/steam/steamapps/common/beamng.drive/content/vehicles/covet.zip' end
local fromUser = function() return 'C:/Users/x/AppData/Local/BeamNG/current/vehicles/covet/rally.pc' end
local odd = { model = { Source = 'Custom' }, configs = { Source = 'Custom' }, current = official.current }
T.check(O.boardFor(odd, fromGame, game) == 'open', 'labelled Custom: open')
local unlabelled = { model = {}, configs = {}, current = official.current }
T.check(O.boardFor(unlabelled, fromGame, game) == 'stock', "no labels, from the game's files: stock")
T.check(O.boardFor(unlabelled, fromUser, game) == 'open', "no labels, from the user folder: open")
T.check(O.boardFor({ model = official.model, configs = official.configs, userDefault = true,
  current = { pc_file = 'settings/default.pc' } }) == 'open', "the player's saved default car: open")
T.check(O.boardFor(nil) == 'open', 'no details: open')
T.check(O.carName(official) == 'Ibishu Covet Rally', 'the car named as rallyRun names it')

local tr = {}
T.check(O.addPoint(tr, 0, 60, 25) and not O.addPoint(tr, 0.2, 60.0001, 25) and O.addPoint(tr, 0.5, 60.0002, 25),
  'a point every half second')
T.check(O.addPoint(tr, 0.7, 60.0003, 25, true) and #tr == 3 and tr[3][1] == 700, 'the finish always')
T.check(O.addPoint(tr, 0.7, 60.0004, 25, true) and #tr == 3 and tr[3][2] == 60.0004, 'the same time: replaced')

------------------------------------------------------------------------------------------ a fake companion
-- The socket hands each request line to `serve`, which returns the answer; answers arrive on the next receive.
local sent, inbox, refused = {}, {}, false
local function serve(req)
  if req.op == 'hello' then return { ok = true, version = 't', server = 'https://board', player = { name = 'Ann' }, queued = 0 } end
  if req.op == 'start' then return { ok = true, token = 'tok1', stageId = 's1' } end
  if req.op == 'submit' then return { ok = true, status = 'ok', pos = 2, of = 5, best = req.run.timeMs } end
  if req.op == 'board' then return { ok = true, of = 1, rows = { { pos = 1, name = 'Ann', timeMs = 300000 } } } end
  if req.op == 'register' then return { ok = true, player = { name = req.name } } end
  return { ok = false, error = 'unknown' }
end
local hold = {}         -- op -> true: its answer is held back until released
local held = {}
local fakeSock = {}
function fakeSock.settimeout() end
function fakeSock.setoption() end
function fakeSock:connect() if refused then return nil, 'connection refused' end return nil, 'timeout' end
function fakeSock:getpeername() return '127.0.0.1' end
function fakeSock:close() end
function fakeSock:send(data)
  for line in data:gmatch('([^\n]*)\n') do
    local req = T.jsonDecode(line)
    sent[#sent + 1] = req
    local a = serve(req)
    a.id = req.id
    if hold[req.op] then held[#held + 1] = a else inbox[#inbox + 1] = T.jsonEncode(a) .. '\n' end
  end
  return #data
end
function fakeSock:receive()
  if #inbox == 0 then return nil, 'timeout', '' end
  -- (at most 40 bytes a call: a line split across receives is put back together)
  local s = table.concat(inbox)
  inbox = {}
  if #s > 40 then inbox[1] = s:sub(41) end
  return nil, 'timeout', s:sub(1, 40)
end
O._socket = { tcp = function() return fakeSock end }

local function frames(n) for _ = 1, n or 3 do O.update(0.1) end end
local function drain() for _ = 1, 400 do O.update(0) if #inbox == 0 then break end end O.update(0) end

------------------------------------------------------------------------------------------ off by default
O._reset()
frames(100)
T.check(#sent == 0 and O.status().on == false, 'off: nothing connects or is sent')
T.check(O.runStart(d) == nil, 'off: no run handle')
local r0
O.request('board', {}, function(r) r0 = r end)
T.check(r0 and r0.ok == false and r0.offline, 'off: a request is answered at once, offline')

------------------------------------------------------------------------------------------ on
O.enable(true)
frames(4)
local st = O.status()
T.check(st.on and st.connected and st.player.name == 'Ann' and st.server == 'https://board', 'on: connected, hello heard')

-- a board: asked once, then cached
local b = O.board(d, 'stock')
T.check(b.asking and not b.data, 'a board asked for')
drain()
b = O.board(d, 'stock')
T.check(b.data and b.data.rows[1].name == 'Ann' and not b.asking, 'a board heard')
local asks = 0
for _, q in ipairs(sent) do if q.op == 'board' then asks = asks + 1 end end
T.check(asks == 1, 'a fresh board is not asked for again')
frames(400)    -- (40 s)
O.board(d, 'stock')
asks = 0
for _, q in ipairs(sent) do if q.op == 'board' then asks = asks + 1 end end
T.check(asks == 2, 'an old one is')

-- a run: token, trace, submission
local h = O.runStart(d)
T.check(h ~= nil, 'a run handle')
drain()
for i = 0, 20 do O.runSample(h, i * 0.25, 60.1 + i * 0.0001, 25.2) end
O.runReset(h, 2.25)
O.runFrame(h, 0.1, 0.05)     -- (slow motion: half speed for a tenth of a second)
O.runFrame(h, 0.1, 0)        -- (paused: not slow motion)
O.runFrame(h, 0.1, 0.1)
O.runFinish(h, { timeS = 15.0, penaltyS = 10, driveS = 5.1, car = 'Ibishu Covet', board = 'stock', lat = 60.2, lon = 25.3 })
drain()
local sub
for _, q in ipairs(sent) do if q.op == 'submit' then sub = q.run end end
T.check(sub and sub.token == 'tok1' and sub.board == 'stock' and sub.timeMs == 15000 and sub.penaltyMs == 10000 and
  sub.car == 'Ibishu Covet' and sub.stage == nil, 'the run sent with its token (and no stage of its own)')
T.check(sub and #sub.trace == 12 and sub.trace[1][1] == 0 and sub.trace[#sub.trace][1] == 5100 and
  sub.trace[#sub.trace][2] == 60.2, 'the trace: every half second, and the finish')
T.check(sub and sub.resets and sub.resets[1] == 2250 and sub.slowMs == 50, 'resets and slow motion sent')
T.check(O.lastResult and O.lastResult.ok and O.lastResult.pos == 2 and O.lastResult.board == 'stock' and
  O.lastResult.stageKey == O.stageKey(d), 'the answer kept, with its stage')

-- (Cathedral, 2026-12-02) a held rewind: the car moved back well after the reset was reported -- that reset's move,
-- reported at its landing instead (not added: Stock counts them), so the board does not call it a jump; a jump with no reset near is left as it is
do
  local function run(jumpAt, resetAt)
    local hh = { trace = {}, resets = {} }
    if resetAt then O.runReset(hh, resetAt) end
    local lat = 60.1
    for i = 0, 80 do
      local t = i * 0.5
      if t == jumpAt then lat = lat - 0.002 else lat = lat + 0.0001 end    -- (~220 m back in one step; 11 m a step)
      O.runSample(hh, t, lat, 25.2)
    end
    return hh.resets
  end
  local r = run(15, 10)
  T.check(#r == 1 and r[1] == 15000, 'a rewind landing 5 s after its reset: the reset reported at its landing (' .. #r .. ')')
  r = run(11, 10)
  T.check(#r == 1 and r[1] == 10000, 'landing within 3 s of the reset: the server already takes it, left as it is')
  T.check(#run(15, nil) == 0, 'a jump with no reset: nothing added (the board flags it)')
  T.check(#run(35, 1) == 1, 'a jump long after the reset: nothing added')
  -- a rewind moving the car back over several points in a row: one jump in the trace
  local hh = { trace = {}, resets = {} }
  local lat = 60.1
  for i = 0, 60 do
    local t = i * 0.5
    if t == 20 then O.runReset(hh, t) end
    if t > 20 and t <= 22 then lat = lat - 0.0006 else lat = lat + 0.0001 end   -- (~67 m back each half second)
    O.runSample(hh, t, lat, 25.2)
  end
  local jumps = 0
  for i = 2, #hh.trace do
    local a, b = hh.trace[i - 1], hh.trace[i]
    local d = require('earthRally/geo').metres(a[2], a[3], b[2], b[3])
    if d > 60 and d / (b[1] - a[1]) * 1000 > 100 then jumps = jumps + 1 end
  end
  -- a jump at the reset, the car still, then another 5 s on: the reset stays on the first (the second is flagged)
  local h2 = { trace = {}, resets = {} }
  O.runSample(h2, 9.5, 60.1, 25.2); O.runReset(h2, 10)
  O.runSample(h2, 10.5, 60.11, 25.2); O.runSample(h2, 11, 60.11, 25.2)
  O.runSample(h2, 15, 60.12, 25.2)
  T.check(h2.resets[1] == 10000, 'a reset that explained its own jump is not moved to a later one (' .. h2.resets[1] .. ')')
  T.check(jumps == 1 and #hh.resets == 1, 'a rewind over four points: one jump, its reset enough (' .. jumps .. ', ' .. #hh.resets .. ')')
  local function jumpsIn(tr)
    local k = 0
    for i = 2, #tr do
      local a, b = tr[i - 1], tr[i]
      local d = require('earthRally/geo').metres(a[2], a[3], b[2], b[3])
      if d > 60 and d / (b[1] - a[1]) * 1000 > 100 then k = k + 1 end
    end
    return k
  end
  -- a rewind that stops a while (replaying the car standing still) then carries on back, landing late: one move
  local h3 = { trace = {}, resets = {} }
  lat = 60.1
  for i = 0, 60 do
    local t = i * 0.5
    if t == 20 then O.runReset(h3, t) end
    if t == 21 or t == 25 then lat = lat - 0.0015 elseif t > 21 and t < 25 then lat = lat + 0 else lat = lat + 0.0001 end
    O.runSample(h3, t, lat, 25.2)
  end
  T.check(jumpsIn(h3.trace) <= 1 and #h3.resets == 1 and h3.resets[1] == 25000,
    'a rewind in two parts with a stop between, landing late: one jump, the reset at its landing (' ..
    jumpsIn(h3.trace) .. ', ' .. tostring(h3.resets[1]) .. ')')
  -- a short recover (no jump), then a teleport forward along the stage 10 s on: not the reset's (the board flags it)
  local h4 = { trace = {}, resets = {} }
  lat = 60.1
  for i = 0, 60 do
    local t = i * 0.5
    if t == 10 then O.runReset(h4, t) end
    if t == 20 then lat = lat + 0.005 else lat = lat + 0.0001 end
    O.runSample(h4, t, lat, 25.2)
  end
  T.check(h4.resets[1] == 10000 and jumpsIn(h4.trace) == 1, 'a jump ahead, onto road not driven: left for the board')
  -- a stage coming back past itself: a jump 30 s after a reset onto road driven two minutes before is not the reset's
  local h5 = { trace = {}, resets = {} }
  lat = 60.1
  for i = 0, 400 do
    local t = i * 0.5
    if t == 170 then O.runReset(h5, t) end
    if t == 175 then lat = 60.1 + 0.0001 * 20 else lat = lat + 0.0001 end   -- (back onto where it was at 10 s)
    O.runSample(h5, t, lat, 25.2)
  end
  T.check(h5.resets[1] == 170000, 'a jump onto road driven long before the reset: left for the board (' .. h5.resets[1] .. ')')
  -- the client's copy of the board's limits matches checks.js
  local f = io.open('online/worker/src/checks.js', 'r')
  local js = f and f:read('*a') or ''
  if f then f:close() end
  local function lim(k) return tonumber(js:match(k .. ':%s*(%d+)')) end
  T.check(lim('JUMP_M') == O.JUMP_M and lim('MAX_SPEED_MS') == O.JUMP_SPEED and lim('RESET_JUMP_MS') == O.RESET_JUMP_MS,
    'JUMP_M, JUMP_SPEED and RESET_JUMP_MS as in checks.js')
end

-- the companion's state asked for again now and then (its queue)
local hellos = 0
for _, q in ipairs(sent) do if q.op == 'hello' then hellos = hellos + 1 end end
frames(110)
local hellos2 = 0
for _, q in ipairs(sent) do if q.op == 'hello' then hellos2 = hellos2 + 1 end end
T.check(hellos2 == hellos + 1, 'hello again after HELLO_EVERY_S')

-- a run that finishes before its token arrives is sent when it does
hold.start = true
local before = #sent
local h2 = O.runStart(d)
drain()
O.runFinish(h2, { timeS = 20, penaltyS = 0, driveS = 20, board = 'open', lat = 60.2, lon = 25.3 })
drain()
local n = 0
for i = before + 1, #sent do if sent[i].op == 'submit' then n = n + 1 end end
T.check(n == 0, 'not sent before its token')
for _, a in ipairs(held) do inbox[#inbox + 1] = T.jsonEncode(a) .. '\n' end
held, hold.start = {}, nil
drain()
for i = before + 1, #sent do if sent[i].op == 'submit' then n = n + 1 end end
T.check(n == 1 and O.lastResult.board == 'open', 'sent once the token is here')

-- a first pass (its line recced as it is driven): the token asked for with only where the stage starts (length 0,
-- which a board without first passes refuses), and the run sent with the whole line's stage once it is known
do
  before = #sent
  local hf = O.runStart(d, true)
  drain()
  local st
  for i = before + 1, #sent do if sent[i].op == 'start' then st = sent[i].stage end end
  T.check(st and st.provisional == true and st.lengthM == 0 and st.start[1] == d.start[1], 'first pass: its token asked for roughly')
  O.runFinish(hf, { timeS = 25, penaltyS = 0, driveS = 25, board = 'stock', lat = 60.2, lon = 25.3 })
  drain()
  n = 0
  for i = before + 1, #sent do if sent[i].op == 'submit' then n = n + 1 end end
  T.check(n == 0, 'first pass: not sent before its whole line')
  local whole = O.stageDesc('Rally', 'SS1', { 60.1001, 25.2 }, { 60.2, 25.3 }, 12345)
  O.runLine(hf, whole)
  O.runLine(hf, whole)
  drain()
  local sub
  for i = before + 1, #sent do if sent[i].op == 'submit' then n = n + 1 sub = sent[i].run end end
  T.check(n == 1 and sub.stage and sub.stage.lengthM == 12345 and not sub.stage.provisional, 'first pass: sent once, with its whole line')
  T.check(O.lastResult.stageKey == O.stageKey(whole), 'first pass: the answer kept on the whole line\'s stage')
  -- the line comes before the finish: sent at the finish
  before = #sent
  local hg = O.runStart(d, true)
  drain()
  O.runLine(hg, whole)
  drain()
  n = 0
  for i = before + 1, #sent do if sent[i].op == 'submit' then n = n + 1 end end
  T.check(n == 0, 'first pass: the line alone sends nothing')
  O.runFinish(hg, { timeS = 26, penaltyS = 0, driveS = 26, board = 'stock', lat = 60.2, lon = 25.3 })
  drain()
  for i = before + 1, #sent do if sent[i].op == 'submit' then n = n + 1 end end
  T.check(n == 1, 'first pass: sent at the finish when its line came first')
  -- never whole: not sent, and said so
  local hd = O.runStart(d, true)
  drain()
  O.runFinish(hd, { timeS = 27, penaltyS = 0, driveS = 27, board = 'stock', lat = 60.2, lon = 25.3 })
  O.runDrop(hd, 'the road was not all read')
  O.runLine(hd, whole)
  drain()
  T.check(not O.lastResult.ok and O.lastResult.error:find('not all read', 1, true), 'first pass: dropped, and said why')
  n = 0
  for i = before + 1, #sent do if sent[i].op == 'submit' then n = n + 1 end end
  T.check(n == 1, 'first pass: a dropped run is not sent after')
  O.runDrop(nil, 'x')
  local he = { firstPass = true, desc = d, error = 'bad stage length' }
  O.runDrop(he, 'the road was not all read', 'ev', 'st')
  T.check(O.lastResult.error:find('first drive', 1, true) and O.lastResult.eventId == 'ev' and O.lastResult.stageId == 'st',
    'first pass: a board without first passes said so, with the stage it was on')
end

-- the companion gone at the finish: the run kept, and sent when it is back
before = #sent
local h4 = O.runStart(d)
drain()
local realSend = fakeSock.send
fakeSock.send = function(self, data) return nil, 'closed', 0 end
O.runFinish(h4, { timeS = 30, penaltyS = 0, driveS = 30, board = 'stock', lat = 60.2, lon = 25.3 })
T.check(O.lastResult.queued and not O.lastResult.ok, 'companion gone: the run kept')
fakeSock.send = realSend
frames(60)          -- (reconnects)
drain()
n = 0
for i = before + 1, #sent do if sent[i].op == 'submit' and sent[i].run.timeMs == 30000 then n = n + 1 end end
T.check(n == 1 and O.lastResult.ok, 'sent once the companion is back')

-- (H60) a submit with no answer in REQUEST_TIMEOUT_S: kept, and sent again while still connected
before = #sent
local h5 = O.runStart(d)
drain()
hold.submit = true
O.runFinish(h5, { timeS = 40, penaltyS = 0, driveS = 40, board = 'stock', lat = 60.2, lon = 25.3 })
frames(math.ceil(O.REQUEST_TIMEOUT_S * 10) + 2)
T.check(O.lastResult.queued and not O.lastResult.ok, 'no answer in time: the run kept')
held, hold.submit = {}, nil      -- (that answer is lost)
frames(math.ceil(O.RESEND_EVERY_S * 10) + 2)
drain()
n = 0
for i = before + 1, #sent do if sent[i].op == 'submit' and sent[i].run.timeMs == 40000 then n = n + 1 end end
T.check(n == 2 and O.lastResult.ok, 'sent again, still connected')
frames(math.ceil(O.RESEND_EVERY_S * 10) + 2)
n = 0
for i = before + 1, #sent do if sent[i].op == 'submit' and sent[i].run.timeMs == 40000 then n = n + 1 end end
T.check(n == 2, 'and not again once taken')

-- naming
local named
O.register('Annie', function(r) named = r end)
drain()
T.check(named and named.ok and O.status().player.name == 'Annie', 'a new name')

------------------------------------------------------------------------------------------ no companion
O._reset()
refused = true
O.enable(true)
frames(60)
st = O.status()
T.check(st.on and not st.connected and st.error and st.error:find('not running'), 'no companion: said why')
T.check(O.board(d, 'stock').error ~= nil, 'no companion: the board says why')
local h3 = O.runStart(d)
O.runFinish(h3, { timeS = 20, penaltyS = 0, driveS = 20, board = 'stock', lat = 60.2, lon = 25.3 })
T.check(O.lastResult and O.lastResult.ok == false and O.lastResult.error:find('not sent'), 'no companion: the run is not sent, and says so')
O.enable(false)
T.check(O.status().on == false, 'off again')

------------------------------------------------------------------------------------------ the helper prompt (#77)
-- The probe: its own socket, connect then close, nothing sent; stepped by update even with the board off.
local pmode, psent, pclosed, pconnects = 'answers', 0, 0, 0
local probeSock = {}
function probeSock.settimeout() end
function probeSock:connect() pconnects = pconnects + 1
  if pmode == 'refuses' then return nil, 'connection refused' end
  return nil, 'timeout' end
function probeSock:getpeername() return '127.0.0.1' end    -- (says yes either way, as on Windows)
function probeSock:send(d) psent = psent + 1 if pmode == 'refuses' then return nil, 'closed' end return #d end
function probeSock:receive() if pmode == 'answers' then return '{"id":0,"ok":true,"version":"0.2.0"}' end
  return nil, 'timeout', '' end
function probeSock:close() pclosed = pclosed + 1 end
local boardSock = O._socket
O._reset()
O._socket = { tcp = function() return probeSock end }
T.check(O.probeResult() == nil, 'probe: nothing looked at yet')
O.probeStart()
T.check(O.probeResult() == 'probing', 'probe: under way')
O.update(0.1)
O.update(0.1)
T.check(O.probeResult() == 'yes' and pclosed == 1 and psent == 1 and not O.enabled(), "probe: the helper answers its hello, closed, board off")
O._reset()
pmode, pclosed, pconnects = 'refuses', 0, 0
O.markLoaded()
O.update(5)
O.probeStart()
T.check(O.probeResult() == 'early' and pclosed == 1, 'probe: refused 5 s after the game started: not trusted')
O.update(11)
O.probeStart()
T.check(O.probeResult() == 'no' and pclosed == 2 and pconnects == 2, 'probe: refused after 15 s is a no, looked at again')
O._reset()
O.update(16)
pmode, pclosed, pconnects = 'silent', 0, 0
O.probeStart()
O.probeStart()
T.check(pconnects == 1, 'probe: not started again while one is under way')
for _ = 1, 15 do O.update(0.1) end
T.check(O.probeResult() == 'probing', 'probe: still waiting at 1.5 s')
for _ = 1, 6 do O.update(0.1) end
T.check(O.probeResult() == 'no' and pclosed == 1, 'probe: no answer in 2 s is a no')
O._reset()
O.update(16)
pclosed = 0
O.probeStart()
O.probeStop()
T.check(O.probeResult() == nil and pclosed == 1, 'probe: stopped (unload): its socket closed')
O.probeStart()
O.enable(false)
T.check(O.probeResult() == nil and pclosed == 2, 'probe: the board turned off closes it too')
O._reset()
O._socket = { tcp = function() error('no luasocket') end }
O.probeStart()
T.check(O.probeResult() == 'unknown', 'probe: no socket library is not a no')
-- the board already connected counts as installed
O._reset()
O._socket = boardSock
refused = false
O.enable(true)
frames(60)
drain()
T.check(O.status().connected and O.probeResult() == 'yes', 'probe: the board connected is a yes')
O.probeStart()
T.check(O.probeResult() == 'yes', 'probe: the board connected, nothing to look for')
O._reset()

-- The show / hide rules
local base = { probe = 'no', version = '1.8.0-alpha' }
local function w(t) local x = {} for k, v in pairs(base) do x[k] = v end for k, v in pairs(t or {}) do x[k] = v end return O.promptWanted(x) end
T.check(w() == true, 'prompt: no helper, never dismissed: shown')
T.check(not w({ probe = 'yes' }) and not w({ probe = 'probing' }) and not w({ probe = 'unknown' }),
  'prompt: only on a no')
T.check(not w({ dismissedFor = '1.8.0-alpha' }), 'prompt: dismissed for this version: hidden')
T.check(w({ dismissedFor = '1.7.3-alpha' }) == true, 'prompt: a new version shows it again')
T.check(not w({ running = true }), 'prompt: not during a stage or full rally')
T.check(not w({ consent = true }), 'prompt: not over the stats question')
T.check(not w({ done = true }), 'prompt: once per menu open')

-- The box remembered with the version, in its own file
local files = {}
local oldR, oldW = rawget(_G, 'jsonReadFile'), rawget(_G, 'jsonWriteFile')
jsonReadFile = function(p) return files[p] end
jsonWriteFile = function(p, t) files[p] = t return true end
T.check(O.promptDismissedFor() == nil, 'prompt: never dismissed')
T.check(O.promptDismiss('1.8.0-alpha') and files[O.PROMPT_FILE].dismissedFor == '1.8.0-alpha', 'prompt: the version written')
O._reset()
T.check(O.promptDismissedFor() == '1.8.0-alpha', 'prompt: the version read back')
jsonReadFile, jsonWriteFile = oldR, oldW
O._reset()

T.done('test_online')
