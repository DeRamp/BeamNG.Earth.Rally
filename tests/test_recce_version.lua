-- The auto recce's version (autoRecce.VERSION) against the code it stands for. Every matched line is stamped with
-- the version that made it, and a line from an older one is recced again live as it is driven (events.matchedStale,
-- liveRecce.lua). That only works if the number goes up whenever the code that makes a line changes, so this keeps a
-- fingerprint of that code (comments and blank space left out) in tests/recce_version.txt, and fails when the code
-- has changed and the fingerprint has not been recorded again.
--
-- When it fails:
--   * the change can alter a matched line (almost every change): bump autoRecce.VERSION, then record:
--       RECORD=1 python tests/run_tests.py test_recce_version
--   * it cannot (a log line, a rename): record without a bump, and say why in the commit:
--       RECORD=1 SAME_VERSION=1 python tests/run_tests.py test_recce_version
local T = dofile(TESTS .. '/testlib.lua')

local ROOT = TESTS .. '/../mod/earth_rally/lua/ge/extensions/earthRally/'
-- The code that decides what a matched line holds.
local FILES = { 'autoRecce.lua', 'junctions.lua', 'liveRecce.lua', 'geo.lua' }
local RECORD = TESTS .. '/recce_version.txt'

function log() end
FS = { fileExists = function() return false end }

-- The code with its comments and blank space taken out, so a comment can be reworded freely.
local function code(text)
  local out = {}
  text = text:gsub('%-%-%[(=*)%[.-%]%1%]', '')     -- (block comments)
  for line in (text .. '\n'):gmatch('(.-)\r?\n') do
    -- (a line comment: '--' outside a string. The sources keep '--' in strings only inside quotes on a line of
    --  their own, which this leaves alone by cutting at the first '--' not inside quotes)
    local cut, quote = nil, nil
    local i = 1
    while i <= #line do
      local c = line:sub(i, i)
      if quote then
        if c == '\\' then i = i + 1 elseif c == quote then quote = nil end
      elseif c == '"' or c == "'" then quote = c
      elseif c == '-' and line:sub(i + 1, i + 1) == '-' then cut = i break end
      i = i + 1
    end
    if cut then line = line:sub(1, cut - 1) end
    line = line:gsub('%s+', ' '):gsub('^ ', ''):gsub(' $', '')
    if line ~= '' then out[#out + 1] = line end
  end
  return table.concat(out, '\n')
end

-- FNV-1a, 32 bits, as hex.
local bit = require('bit')
local function fnv(s)
  local h = 0x811c9dc5
  for i = 1, #s do
    h = bit.bxor(h, s:byte(i))
    h = bit.tobit(h * 0x01000193 % 0x100000000)
  end
  return bit.tohex(h)
end

local parts = {}
for _, f in ipairs(FILES) do
  local fh = io.open(ROOT .. f, 'rb')
  T.check(fh ~= nil, f .. ' is there')
  if fh then
    parts[#parts + 1] = f .. '\n' .. code(fh:read('*a'))
    fh:close()
  end
end
local print_ = fnv(table.concat(parts, '\n'))

local ar = require('earthRally/autoRecce')
T.check(type(ar.VERSION) == 'number' and ar.VERSION >= 1, 'autoRecce.VERSION is a number')

local recV, recP = nil, nil
do
  local fh = io.open(RECORD, 'rb')
  if fh then
    local s = fh:read('*a')
    fh:close()
    recV, recP = tonumber(s:match('version%s*=%s*(%d+)')), s:match('fingerprint%s*=%s*(%x+)')
  end
end

if os.getenv('RECORD') == '1' then
  if recV and recP ~= print_ and ar.VERSION <= recV and os.getenv('SAME_VERSION') ~= '1' then
    T.check(false, string.format('the auto recce code changed but autoRecce.VERSION is still %d: bump it (old ' ..
      'lines are then recced again), or record with SAME_VERSION=1 if this change cannot alter a line', ar.VERSION))
  else
    local fh = io.open(RECORD, 'wb')
    fh:write(string.format('version = %d\nfingerprint = %s\n', ar.VERSION, print_))
    fh:close()
    print(string.format('recorded: version %d, fingerprint %s', ar.VERSION, print_))
    recV, recP = ar.VERSION, print_
  end
end

T.check(recV ~= nil and recP ~= nil, 'tests/recce_version.txt holds a version and a fingerprint')
T.check(recV == ar.VERSION, string.format('autoRecce.VERSION (%s) is the one recorded (%s): record again',
  tostring(ar.VERSION), tostring(recV)))
T.check(recP == print_, string.format('the auto recce code is the code recorded (fingerprint %s, recorded %s). ' ..
  'If this change can alter a matched line, bump autoRecce.VERSION; then: RECORD=1 python tests/run_tests.py ' ..
  'test_recce_version (SAME_VERSION=1 as well when it cannot)', print_, tostring(recP)))

-- the stamp, and what it means for a line
local events = require('earthRally/events')
T.check(events.matchedStale({ points = {} }) == true, 'a matched line with no version is stale')
T.check(events.matchedStale({ recceVersion = ar.VERSION - 1 }) == true, 'an older version is stale')
T.check(events.matchedStale({ recceVersion = ar.VERSION }) == false, 'this version is not stale')
T.check(events.matchedStale(nil) == false, 'no line is not stale')

T.done('test_recce_version')
