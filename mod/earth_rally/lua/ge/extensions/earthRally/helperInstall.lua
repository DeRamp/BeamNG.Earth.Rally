-- earthRally/helperInstall: install and start the Leaderboards helper from the game, in one press (after Earth
-- Traffic's helperinstall.lua, 2026-12-04).
--
-- BeamNG.Earth's Add-ons page works through beamngEarth_settings.uiAddon* (its settings.lua -> addons.lua):
-- uiAddonAdd(repo) puts a GitHub repository on the player's own list, uiAddonInstall(id, agreed) downloads its release
-- file (checked against GitHub's SHA-256) and uiAddonManage(id, 'start' | 'autostart_on') runs it with BeamNG.Earth's
-- own Python. We call the same functions, but only after the player pressed Install next to M.NOTICE (the owner,
-- 2026-12-04: one press, never on its own), which says what BeamNG.Earth's own notice says (who made it, that
-- BeamNG.Earth did not, that it runs a program on this PC): BeamNG.Earth's rule is that only the player's own action
-- adds an add-on. These are its page's calls, not its documented beamngEarth_api, so every call is guarded, and any
-- failure ends in the manual steps (M.MANUAL).
local M = {}

M.REPO = 'DeRamp/earth-rally-leaderboards'
M.TIMEOUT_S = 120             -- no progress (a new step, or a new download status) this long: given up
M.APP_GONE_CHECKS = 5         -- BeamNG.Earth's app not connected this many checks in a row: given up
M.STEP_S = 1
M.CONNECT_S = 60              -- after Start, the helper given this long to say hello ('quiet' after; a hello
                              -- later still makes it done)
M.MANUAL = 'In BeamNG.Earth, open Add-ons > Add from GitHub, paste DeRamp/earth-rally-leaderboards, press Install, '
  .. 'then Start, and tick "Start with BeamNG.Earth".'
M.NOTICE = 'Leaderboards need a small helper program by DeRamp (not made by BeamNG.Earth) that runs beside the game '
  .. 'and sends your times. Installing it lets BeamNG.Earth download it from github.com/DeRamp/earth-rally-leaderboards '
  .. 'and run it on this PC, now and each time BeamNG.Earth starts.'
M.APP_TEXT = 'Open the BeamNG.Earth app, then try again.'
M.QUIET_TEXT = 'The helper is installed but not answering. Restart BeamNG.Earth, or start it in its Add-ons page.'

-- step: find | adding | install | installing | start | (stopping: running but silent, restarted) | starting, then done (the helper said hello) | quiet (started,
-- no hello in CONNECT_S) | failed. text: what the player is shown; error: the reason, for the log.
local job = nil      -- { step, t0, wait, id, text, error, startedAt, gone, seen }
local clock = 0
local connected = nil         -- function() -> true once the board's socket has the helper's hello

-- (fields: the tests replace them)
M.settings = function() return rawget(_G, 'beamngEarth_settings') end

local function call(name, ...)
  local s = M.settings()
  if type(s) ~= 'table' or type(s[name]) ~= 'function' then return nil, 'BeamNG.Earth add-ons are not available' end
  local ok, r = pcall(s[name], ...)
  if not ok then return nil, tostring(r) end
  if type(r) == 'table' and r.ok == false then return nil, tostring(r.error or 'refused') end
  return r
end

-- Can this game install it? (BeamNG.Earth loaded and its add-on page functions there)
function M.available()
  local s = M.settings()
  return type(s) == 'table' and type(s.uiAddonAdd) == 'function' and type(s.uiAddonInstall) == 'function'
    and type(s.uiAddonManage) == 'function' and type(s.uiAddons) == 'function'
end

local function card()
  local st = call('uiAddons')
  if type(st) ~= 'table' or type(st.addons) ~= 'table' then return nil, nil end
  for _, a in ipairs(st.addons) do
    if type(a) == 'table' and type(a.repo) == 'string' and a.repo:lower() == M.REPO:lower() then return a, st end
  end
  return nil, st
end

-- The helper's card on BeamNG.Earth's list, for the page: { installed, running } or nil (not listed, or no list).
function M.card()
  if not M.available() then return nil end
  local c = card()
  return c and { installed = c.installed == true, running = c.running == true } or nil
end

local function fail(why, text)
  job.step, job.error = 'failed', tostring(why)
  job.text = text or ('Could not install the helper. ' .. M.MANUAL)
  local lg = rawget(_G, 'log')
  if lg then lg('W', 'earthRally', 'helper install failed: ' .. tostring(why)) end
end

function M.busy() return job ~= nil and job.step ~= 'done' and job.step ~= 'quiet' and job.step ~= 'failed' end

-- The player pressed Install (or Try again, or Start). isConnected: online's "the helper said hello".
function M.start(isConnected)
  connected = isConnected or connected
  if M.busy() then return job end
  job = { step = 'find', t0 = clock, wait = 0, gone = 0, text = 'Installing the helper...' }
  if not M.available() then fail('BeamNG.Earth add-ons are not available') end
  return job
end

-- Each frame (main.lua onUpdate), real time.
function M.update(dt)
  clock = clock + (dt or 0)
  if job and job.step == 'quiet' and connected and connected() then job.step, job.text = 'done', 'Leaderboards are ready.' end
  if not M.busy() then return end
  job.wait = job.wait - (dt or 0)
  if job.wait > 0 then return end
  job.wait = M.STEP_S
  local c, st = card()
  -- (BeamNG.Earth's app gone, or its list not there: said after a few checks, not after the whole timeout)
  if type(st) ~= 'table' or st.connected == false then job.gone = job.gone + 1 else job.gone = 0 end
  if job.gone >= M.APP_GONE_CHECKS then fail('the BeamNG.Earth app is not connected', M.APP_TEXT) return end
  if job.gone > 0 then return end
  -- (progress: a new step or a new download status; none for TIMEOUT_S and it is given up)
  local seen = job.step .. '|' .. tostring(c and type(c.status) == 'table' and c.status.text or '')
  if seen ~= job.seen then job.seen, job.t0 = seen, clock end
  if clock - job.t0 > M.TIMEOUT_S then
    fail('it took too long', 'The helper is taking a while. Check Add-ons in BeamNG.Earth.') return
  end
  if c and type(c.status) == 'table' and c.status.state == 'error'
    and (job.step == 'installing' or job.step == 'starting') then fail(c.status.text) return end
  if job.step == 'find' then
    if c then job.id, job.step = c.id, 'install'
    elseif type(st) == 'table' and st.loaded ~= false then   -- (not listed once the list is there: added)
      local _, err = call('uiAddonAdd', M.REPO)
      if err then fail(err) return end
      job.step = 'adding'
    end
  elseif job.step == 'adding' then
    if c then job.id, job.step = c.id, 'install'
    elseif type(st) == 'table' and type(st.adding) == 'table' and st.adding.state == 'error' then fail(st.adding.text) end
  elseif job.step == 'install' then
    if c and c.installed then job.step = 'start'
    else
      local _, err = call('uiAddonInstall', job.id, true)
      if err then fail(err) return end
      job.step, job.text = 'installing', 'Downloading the helper...'
    end
  elseif job.step == 'installing' then
    if c and c.installed then job.step = 'start' end
  elseif job.step == 'start' then
    call('uiAddonManage', job.id, 'autostart_on')
    -- (running but not answering: restarted, once)
    if c and c.running and not job.restarted and not (connected and connected()) then
      local _, err = call('uiAddonManage', job.id, 'stop')
      if err then fail(err) return end
      job.restarted, job.step, job.text = true, 'stopping', 'Restarting the helper...'
      return
    end
    if not (c and c.running) then
      local _, err = call('uiAddonManage', job.id, 'start')
      if err then fail(err) return end
    end
    job.step, job.text, job.startedAt = 'starting', 'Starting the helper...', clock
  elseif job.step == 'stopping' then
    if c and not c.running then job.step = 'start' end
  elseif job.step == 'starting' then
    if connected and connected() then job.step, job.text = 'done', 'Leaderboards are ready.'
    elseif clock - job.startedAt > M.CONNECT_S then job.step, job.text = 'quiet', M.QUIET_TEXT end
  end
end

-- { step, text, error } or nil
function M.state() return job end
function M.reset() job, clock, connected = nil, 0, nil end
-- A finished install forgotten (each menu open: the page then says what is true now, not how the last press ended).
function M.clear() if not M.busy() then job = nil end end

return M
