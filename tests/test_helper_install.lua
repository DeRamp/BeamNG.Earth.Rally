-- helperInstall.lua: the Leaderboards helper added, downloaded and started through a fake of BeamNG.Earth's Add-ons
-- page (its settings.lua uiAddon* calls, as addons.lua answers them).
local T = dofile(TESTS .. '/testlib.lua')
local H = require('earthRally/helperInstall')

-- A fake add-ons page. opts: { listed, installed, running, addError, installError, slowAdd }
local function fake(opts)
  opts = opts or {}
  local f = { calls = {}, addons = {}, adding = nil, connected = true }
  if opts.listed then
    f.addons[1] = { id = 'er', repo = 'deramp/Earth-Rally-Leaderboards', installed = opts.installed == true,
      running = opts.running == true }
  end
  local function log(...) f.calls[#f.calls + 1] = table.concat({ ... }, ' ') end
  f.api = {
    uiAddons = function() return { addons = f.addons, adding = f.adding, connected = f.connected } end,
    uiAddonAdd = function(repo)
      log('add', repo)
      if opts.addError then return { ok = false, error = opts.addError } end
      f.addons[#f.addons + 1] = { id = 'er', repo = repo, installed = false, running = false }
      return { ok = true }
    end,
    uiAddonInstall = function(id, agreed)
      log('install', id, tostring(agreed))
      if agreed ~= true then return { ok = false, error = 'needs your agreement first' } end
      if opts.installError then f.addons[1].status = { state = 'error', text = opts.installError } return { ok = true } end
      f.addons[1].installed = true
      return { ok = true }
    end,
    uiAddonManage = function(id, op)
      log('manage', id, op)
      if op == 'stop' then f.addons[1].running = false end
      if op == 'start' and opts.startError then f.addons[1].status = { state = 'error', text = opts.startError }
      elseif op == 'start' then f.addons[1].running = true end
      return { ok = true }
    end,
  }
  H.settings = function() return f.api end
  return f
end

local function run(seconds, connected)
  H.update(0)
  for _ = 1, seconds do H.update(1) end
end

-- not there: the steps by hand
H.reset()
H.settings = function() return nil end
T.check(not H.available(), 'no BeamNG.Earth: not available')
local j = H.start()
T.check(j.step == 'failed' and j.text:find('Add from GitHub', 1, true), 'no BeamNG.Earth: fails with the steps by hand')

-- a new player: added, installed with agreement, autostart ticked, started, then the hello
H.reset()
local f = fake()
local up = false
T.check(H.available(), 'BeamNG.Earth there: available')
H.start(function() return up end)
run(6)
T.check(f.calls[1] == 'add DeRamp/earth-rally-leaderboards', 'added from GitHub')
T.check(f.calls[2] == 'install er true', 'installed, with the agreement the player gave by pressing Install')
local joined = table.concat(f.calls, '|')
T.check(joined:find('manage er autostart_on', 1, true) and joined:find('manage er start', 1, true), 'autostart ticked and started')
T.check(H.state().step == 'starting' and H.busy(), 'waits for the helper to answer')
up = true
run(2)
T.check(H.state().step == 'done' and not H.busy(), 'done once the helper says hello')

-- already installed and running: nothing downloaded or started again
H.reset()
f = fake({ listed = true, installed = true, running = true })
H.start(function() return true end)
run(5)
joined = table.concat(f.calls, '|')
T.check(not joined:find('add ', 1, true) and not joined:find('install', 1, true) and not joined:find('manage er start', 1, true),
  'installed and running: not added, installed or started again')
T.check(H.state().step == 'done', 'installed and running: done')

-- running but not answering: stopped and started again, once
H.reset()
f = fake({ listed = true, installed = true, running = true })
local hello = false
H.start(function() return hello end)
run(6)
joined = table.concat(f.calls, '|')
T.check(joined:find('manage er stop', 1, true) and joined:find('manage er start', 1, true), 'silent: restarted')
hello = true
run(1)
T.check(H.state().step == 'done', 'restarted, then the hello: done')

-- installed, not running, no hello within CONNECT_S: quiet, and a press again starts over
H.reset()
f = fake({ listed = true, installed = true })
H.start(function() return false end)
run(H.CONNECT_S + 5)
T.check(H.state().step == 'quiet' and not H.busy(), 'started but no hello: quiet after CONNECT_S')
T.check(H.card().installed and H.card().running, 'the card as the page sees it')
local late = false
H.reset()
fake({ listed = true, installed = true })
H.start(function() return late end)
run(H.CONNECT_S + 5)
late = true
run(1)
T.check(H.state().step == 'done', 'quiet, then the hello: done')
H.clear()
T.check(H.state() == nil, 'a finished install forgotten on the next menu open')
H.reset()
fake({ listed = true, installed = true })
H.start(function() return false end)
run(H.CONNECT_S + 5)
T.check(H.start().step == 'find', 'quiet: Try again starts over')
H.clear()
T.check(H.state() ~= nil, 'an install under way is not forgotten')

-- the list not loaded yet: nothing added until it is
H.reset()
f = fake({ listed = true, installed = true, running = true })
local listed = f.addons
f.addons = {}
local rawUi = f.api.uiAddons
f.api.uiAddons = function() local r = rawUi() r.loaded = (f.addons == listed) return r end
H.start(function() return true end)
run(3)
T.check(#f.calls == 0, 'list not loaded: nothing added')
f.addons = listed
run(4)
T.check(#f.calls == 1 and f.calls[1] == 'manage er autostart_on' and H.state().step == 'done', 'list loaded: found, not added')

-- the start refused by BeamNG.Earth's server: failed with the steps, not quiet
H.reset()
fake({ listed = true, installed = true, startError = 'no Python' })
H.start(function() return false end)
run(5)
T.check(H.state().step == 'failed' and H.state().error == 'no Python', 'start refused: failed with its reason')
T.check(not H.state().text:find('no Python', 1, true) and H.state().text:find('Add from GitHub', 1, true),
  'the player is shown the steps, not the raw reason')

-- BeamNG.Earth's app not connected: said in a few seconds
H.reset()
f = fake()
f.connected = false
H.start(function() return false end)
run(H.APP_GONE_CHECKS + 1)
T.check(H.state().step == 'failed' and H.state().text == H.APP_TEXT, 'app not connected: open it and try again')
T.check(#f.calls == 0, 'app not connected: nothing asked of it')

-- a slow download that keeps moving is not given up
H.reset()
f = fake()
f.api.uiAddonInstall = function() f.addons[1].status = { state = 'progress', text = '0%' } return { ok = true } end
H.start(function() return false end)
for i = 1, H.TIMEOUT_S * 2 do if f.addons[1] and f.addons[1].status then f.addons[1].status.text = tostring(i) .. '%' end H.update(1) end
T.check(H.state().step == 'installing', 'a download still moving after TIMEOUT_S: still waiting (' .. tostring(H.state().step) .. ' ' .. tostring(H.state().error) .. ')')

-- failures end in the steps by hand
H.reset()
fake({ addError = 'GitHub said no' })
H.start(function() return false end)
run(3)
T.check(H.state().step == 'failed' and H.state().error == 'GitHub said no' and H.state().text:find('Add from GitHub', 1, true),
  'add refused: failed, with the steps by hand')
H.reset()
fake({ installError = 'SHA-256 mismatch' })
H.start(function() return false end)
run(5)
T.check(H.state().step == 'failed' and H.state().error == 'SHA-256 mismatch', 'download failed: failed with its reason')

-- a second press while it runs: the same job
H.reset()
fake()
local a = H.start(function() return false end)
T.check(H.start() == a, 'a second press: the same job')
-- stuck: gives up after TIMEOUT_S
H.reset()
f = fake()
f.api.uiAddonAdd = function() return { ok = true } end   -- (added, but never shows on the list)
H.start(function() return false end)
run(H.TIMEOUT_S + 2)
T.check(H.state().step == 'failed' and H.state().error == 'it took too long', 'never listed: gives up')
T.check(H.state().text:find('Add-ons', 1, true), 'given up: where to look')
-- a page call that throws: failed, not an error in the game
H.reset()
f = fake()
f.api.uiAddonAdd = function() error('boom') end
H.start(function() return false end)
run(2)
T.check(H.state().step == 'failed', 'a call that throws: failed')

T.done('test_helper_install')
