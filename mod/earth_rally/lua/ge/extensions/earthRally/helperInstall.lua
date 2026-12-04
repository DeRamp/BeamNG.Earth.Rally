-- earthRally/helperInstall: install and start the Leaderboards helper from the game, in one press (after Earth
-- Traffic's helperinstall.lua, 2026-12-04).
--
-- BeamNG.Earth's Add-ons page works through beamngEarth_settings.uiAddon* (its settings.lua -> addons.lua):
-- uiAddonAdd(repo) puts a GitHub repository on the player's own list, uiAddonInstall(id, agreed) downloads its release
-- file (checked against GitHub's SHA-256) and uiAddonManage(id, 'start' | 'autostart_on') runs it with BeamNG.Earth's
-- own Python. We call the same functions, but only after the player pressed Install (or Turn on) next to M.NOTICE,
-- which says what BeamNG.Earth's own notice says (who made it, that BeamNG.Earth did not, that it runs a program on
-- this PC): BeamNG.Earth's rule is that only the player's own action adds an add-on. These are its page's calls, not
-- its documented beamngEarth_api, so every call is guarded, and any failure ends in the manual steps (M.MANUAL).
local M = {}

M.REPO = 'DeRamp/earth-rally-leaderboards'
M.TIMEOUT_S = 180
M.STEP_S = 1
M.CONNECT_S = 20              -- after Start, the board's socket given this long to say hello before it counts as done
M.MANUAL = 'In BeamNG.Earth, open Add-ons > Add from GitHub, paste DeRamp/earth-rally-leaderboards, press Install, '
  .. 'then Start, and tick "Start with BeamNG.Earth".'
M.NOTICE = 'Leaderboards need a small helper program by DeRamp (not made by BeamNG.Earth) that runs beside the game '
  .. 'and sends your times. Installing it lets BeamNG.Earth download it from github.com/DeRamp/earth-rally-leaderboards '
  .. 'and run it on this PC.'

local job = nil      -- { step, t0, wait, id, text, error, startedAt }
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
  if type(st) ~= 'table' or type(st.addons) ~= 'table' then return nil, st end
  for _, a in ipairs(st.addons) do
    if type(a) == 'table' and type(a.repo) == 'string' and a.repo:lower() == M.REPO:lower() then return a, st end
  end
  return nil, st
end

local function fail(why)
  job.step, job.error = 'failed', tostring(why)
  job.text = 'Could not install the helper (' .. tostring(why) .. '). ' .. M.MANUAL
end

-- The player pressed Install (or turned Leaderboards on). isConnected: online's "the helper said hello".
function M.start(isConnected)
  connected = isConnected or connected
  if job and job.step ~= 'done' and job.step ~= 'failed' then return job end
  job = { step = 'find', t0 = clock, wait = 0, text = 'Installing the helper...' }
  if not M.available() then fail('BeamNG.Earth add-ons are not available') end
  return job
end

-- Each frame (main.lua onUpdate), real time.
function M.update(dt)
  clock = clock + (dt or 0)
  if not job or job.step == 'done' or job.step == 'failed' then return end
  if clock - job.t0 > M.TIMEOUT_S then fail('it took too long') return end
  job.wait = job.wait - (dt or 0)
  if job.wait > 0 then return end
  job.wait = M.STEP_S
  local c, st = card()
  if job.step == 'find' then
    if c then job.id, job.step = c.id, 'install'
    else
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
    if c and c.installed then job.step = 'start'
    elseif c and type(c.status) == 'table' and c.status.state == 'error' then fail(c.status.text) end
  elseif job.step == 'start' then
    call('uiAddonManage', job.id, 'autostart_on')
    if not (c and c.running) then
      local _, err = call('uiAddonManage', job.id, 'start')
      if err then fail(err) return end
    end
    job.step, job.text, job.startedAt = 'starting', 'Starting the helper...', clock
  elseif job.step == 'starting' then
    if connected and connected() then job.step, job.text = 'done', 'Helper running.'
    elseif clock - job.startedAt > M.CONNECT_S then
      -- (running as far as BeamNG.Earth knows, but no hello: Leaderboards may be off, or it is still starting.
      -- Done all the same: the leaderboard card says if it still cannot reach it.)
      job.step, job.text = 'done', 'Helper installed.'
    end
  end
end

-- { step, text, error } or nil
function M.state() return job end
function M.busy() return job ~= nil and job.step ~= 'done' and job.step ~= 'failed' end
function M.reset() job, clock, connected = nil, 0, nil end

return M
