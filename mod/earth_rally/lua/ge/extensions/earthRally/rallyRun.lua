-- earthRally/rallyRun: the full rally in the game (1.7.0, docs/plan-1.7.0.md). rally.lua keeps the rally's rules and
-- numbers; this drives it: the stages got ready, the car put at the start and at each service on the map, the
-- transits driven between them, the stages started through the runner, the time card's data, recovery, service (the
-- car repaired, the rally saved), leaving and coming back, retiring, and the finish kept for the Results tab.
--
--   the save   /earthRally/rallies/<rallyId>.json: { format, current = the rally as it was at its last service (or
--              its start), finished = [rally.finished...] }. Written only at the start and at each service: leave
--              anywhere else and you come back at the last service (the user's rule: damage never needs saving).
--   recovery   BeamNG's own (reset, recover, reload, teleports, the vehicle menus) blocked for the whole rally, put
--              back when it ends or is left; the mod's Backspace (D-pad right on a pad) is the rally's recovery
--              (main.backOnRoad): Casual -> back on the stage line, free; Realistic -> the Recover? question, then
--              Super Rally and the car taken to the service it rejoins at.
--   the map    (#26, #31, #33) the start, each service and each overnight is a place from the event file. The rally
--              begins at the start; a service is driven into (GPS arrows, stopped at its board: #67, #68); a recovery
--              and an overnight move
--              the car there. Out of each, the next stage is driven to: its run loads as the car arrives
--              (runner.armApproach, sticky). A stop with no place on the map is done where the car is.
--   the prep   (#23, #30) starting (and continuing) a rally runs the auto recce on every stage still to come that
--              has no line yet (main.lua drives it: M.prep*), then holds out of the rally every stage whose line
--              has stretches with no road on the map.
--   the menu   main.lua sets M.ui = { openCard(), closeMenu() }.
--   the clock  (the rally-loop plan, item 1) a timed rally (rally.lua, R.timed) keeps its own clock, R.clock.t (local
--              time, worldTime.lua): it runs with game time (main.lua's dtSim), stops under a loading screen or a menu
--              (M.clockPaused), runs on real time while you wait at a time control for your minute, and jumps to a
--              stop's scheduled out time (rally.serviceOut). The runner's clock is this one during a timed rally
--              (runner.rallyClock). Due times at the time controls, late and early check-ins, road penalties: below.
--   the sky    (plan E) BeamNG.Earth's clock follows the rally clock's local hour and its weather the stage's stored
--              weather (the road section before a stage: that stage's; a stop: the next stage's), through
--              earthAdapter.setScene: at the start, out of each stop, at each stage's load and after each jump of
--              the clock; given back when the rally ends or is left.
local runner = require('earthRally/runner')
local rally = require('earthRally/rally')
local events = require('earthRally/events')
local menu = require('earthRally/menu')
local earth = require('earthRally/earthAdapter')
local geo = require('earthRally/geo')
local props = require('earthRally/props')
local parkSite = require('earthRally/parkSite')
local carShape = require('earthRally/carShape')
local wt = require('earthRally/worldTime')
local settings = require('earthRally/settings')

local M = {}
local logTag = 'earthRally'

M.DIR = '/earthRally/rallies/'
M.FORMAT = 1
M.FILTER = 'earthRallyRally'
-- BeamNG's actions that move, reset, repair or swap the car, blocked during a rally (as its career mode blocks them:
-- career.lua blockInputActions; core/input/actionFilter.lua's groups vehicleTeleporting, vehicleMenues,
-- vehicleSwitching, physicsControls and funStuff). (bug sweep A1) Not reset_physics: during a rally the game's reset
-- is the rally's recovery (main.lua resetWrapSync), as Backspace and D-pad right are.
M.BLOCKED = {
  'reset_all_physics', 'recover_vehicle', 'recover_vehicle_alt', 'recover_to_last_road',
  'reload_vehicle', 'reload_all_vehicles', 'loadHome', 'saveHome', 'dropPlayerAtCamera', 'dropPlayerAtCameraNoReset',
  'vehicle_selector', 'parts_selector', 'vehicledebugMenu', 'switch_previous_vehicle', 'switch_next_vehicle',
  'slower_motion', 'faster_motion', 'toggle_slow_motion',
  'forceField', 'funBoom', 'funBreak', 'funExtinguish', 'funFire', 'funHinges', 'funTires', 'funRandomTire',
  'latchesOpen', 'latchesClose', 'funBoost', 'funBoostBackwards', 'funFling', 'funFlingDownward',
}
-- (notes-rally-loop 3) Casual: the game's recovery (the rewind) stays open, so a broken car can carry on; a rewind on
-- a stage costs the stage's reset penalty as on Drive stage (runner.onReset, run.casual). The rest as Realistic.
-- (2026-11-26) The game's own reset (reset_physics) does not take the car back to its last reset point, far off the
-- stage: main.lua redirects it to the rally's recovery, which mends the car in Casual (recoverKey).
M.CASUAL_OPEN = { recover_vehicle = true, recover_vehicle_alt = true, recover_to_last_road = true }
function M.blockedFor(mode)
  local out = {}
  for _, a in ipairs(M.BLOCKED) do
    if not (mode == 'casual' and M.CASUAL_OPEN[a]) then out[#out + 1] = a end
  end
  return out
end
-- (#67) A stop driven to is checked in only once the car is stopped (runner.STOPPED_MS): within BOARD_ARRIVE_M of its
-- board when its board and tent are down (#68), else within ARRIVE_NEAR_M of its point (the venue, not always on a
-- road). Driven through, nothing happens: the GPS keeps pointing there, the HUD line says to stop.
M.BOARD_ARRIVE_M = 25
M.ARRIVE_NEAR_M = 500
M.ARRIVE_POLL_S = 0.5     -- (looked at this often)
-- (service parks, parkSite.lua) A stop with its park put down: checked in as the car passes its Service in boards
-- (within PARK_IN_M of them) and arrived once it is stopped in its bay (grown by BAY_GROW_M); a teleport there waits up
-- to PARK_WAIT_S for the park before setting the car down in its bay.
M.PARK_IN_M = 9
M.BAY_GROW_M = 1.5
M.PARK_WAIT_S = 20
M.PARK_HOLD_S = 4         -- (a driven arrival held this long at most for a park still being worked out)
M.MOVE_WAIT_S = 120       -- a move to a stop: the world given this long to load there, then the stop done anyway
M.GAP_HOLD_M = 250        -- a stage whose line has more than this of road missing on the map is held out (#30)

M.ui = {}
local R = nil          -- the rally in progress (rally.lua's r), or nil
local savedResults     -- the results in its save (leaveInfo: what leaving now loses)
local ev, board = nil, nil
local blocked = false
local card = nil       -- the last stage's card for the results card: { ss, name, timeS, stage = standing, overall }
local recoveredAt = nil -- (the Super Rally card: shown once at the stop rejoined at)
-- (#58, #69) a question up with no stage under way: { loadAsk = { ss, name, km } } or { ask = { ..., transit = true } },
-- with its key for the HUD's stream. The game is paused while it (or a stage's own Recover?) is up: main.lua.
local question = nil
local loop = nil       -- Realistic: the times since the last save ({ results, started }), kept in the save file
local move = nil       -- the car on its way to a stop by teleport: { item, t, ready }
local toStop = nil     -- a service being driven to: { item, lat, lon, t, distM }
local transitGps = nil -- the next stage's GPS, to set again once the stage before has let the arrows go (#42)
local prep = nil       -- the stages being got ready: { list = [stage], i, then = fn, done = {}, current }
local wait = nil       -- (a timed rally) at a time control before your minute: { item, dueT, tc }
local world = nil      -- the sky last set to the rally clock: { t (rally clock then), real (realT then) }
local worldDue = false -- (a jump of the clock made while it was paused: the sky set as it runs again)
local worldFailed = false -- (BeamNG.Earth said no: not asked again until the clock's next real jump)
local realT = 0        -- (real seconds, for the sky's drift from the rally clock)
local wasPaused = false
local skipFor = nil    -- (the stage whose transit was skipped: on time at its check-in, M.atControl)
local skipClock        -- (below, M.canSkip)
local skippedAt = nil  -- (realT of the last skip of a wait: the same key press's Interact swallowed, M.interactHeld)
-- (main.lua) the rally clock stops while this says so: a loading screen or a menu up
M.clockPaused = function() return false end

local function say(text, s, kind, title) pcall(runner.say, text, s or 4, kind or 'info', title) end
local stageName                  -- (below)
-- (a run of the rally loaded and not over: no road section being driven)
local function runLiveAny()
  local r = runner.current()
  return r ~= nil and r.inRally == true and r.state ~= 'finished' and r.state ~= 'failed'
end

------------------------------------------------------------------------------------------ the rally clock

local function timed()
  return R ~= nil and R.timed == true and type(R.clock) == 'table' and type(R.clock.t) == 'number'
end
function M.clockNow() return timed() and R.clock.t or nil end

-- (the runner's clock during a timed rally's run: runner.rallyClock)
runner.rallyClock = {
  now = function() return timed() and R.clock.t or nil end,
  shift = function(sec) if timed() and type(sec) == 'number' then R.clock.t = R.clock.t + sec end end,
}

-- Where the rally is, for its sky and its zone's offset: the start's place, else nil.
local function placeOf(r)
  local st = r and r.order and r.order[1]
  return st and st.place or nil
end

local function clockPausedNow()
  local ok, p = pcall(M.clockPaused)
  return ok and p == true
end

-- (E) The stored weather a place in the rally has: the road section before a stage and the stage itself, that
-- stage's; a stop, the next stage's. nil: none stored (the player's own weather), or the rally over.
local function weatherItem(r)
  if not r or rally.over(r) then return nil end
  for i = r.pos or 1, #(r.order or {}) do
    local it = r.order[i]
    if it.kind == 'stage' then return it end
  end
  return nil
end
local function weatherOf(it)
  if not it then return nil end
  if type(it.weather) == 'table' then return it.weather end
  -- (a rally saved before its pack had weather: the event's pass)
  local e = ev or (R and menu.findEvent(R.eventId))
  for _, p in ipairs(e and type(e.itinerary) == 'table' and e.itinerary or {}) do
    if tostring(p.ss) == tostring(it.ss) and type(p.weather) == 'table' then return p.weather end
  end
  return nil
end
M._weatherOf = weatherOf

-- (the time card's word for a stage's weather: { text, tempC, icon, night }, nil with none stored)
local WX_TEXT = { [0] = 'clear', [1] = 'mainly clear', [2] = 'partly cloudy', [3] = 'overcast', [45] = 'fog',
  [48] = 'fog' }
function M.weatherWord(w)
  if type(w) ~= 'table' then return nil end
  local code = tonumber(w.code) or -1
  local night = w.isDay == false
  local text, icon = WX_TEXT[code], nil
  if code >= 95 then text, icon = 'thunderstorm', 'storm'
  elseif code >= 85 and code <= 86 then text, icon = 'snow showers', 'snow'
  elseif code >= 80 and code <= 82 then text, icon = 'showers', 'rain'
  elseif code >= 71 and code <= 77 then text, icon = 'snow', 'snow'
  elseif code >= 61 and code <= 67 then text, icon = 'rain', 'rain'
  elseif code >= 51 and code <= 57 then text, icon = 'drizzle', 'rain'
  elseif code == 45 or code == 48 then icon = 'fog'
  elseif code == 2 or code == 3 then icon = 'cloud'
  elseif code == 0 or code == 1 then icon = night and 'moon' or 'sun' end
  if w.fog == true and not icon then text, icon = 'fog', 'fog' end
  if not text then return nil end
  local t = tonumber(w.tempC) or tonumber(w.slTempC)
  return { text = text, tempC = t and math.floor(t + 0.5) or nil, icon = icon or 'cloud', night = night }
end

-- BeamNG.Earth's clock and weather set for where the rally is (plan E, earthAdapter.setScene): the clock to the rally
-- clock's local hour (a timed rally), the weather to the stage's stored weather (weatherOf). off: given back (also
-- what a Lua reload left set). resync: only to catch up with drift or a pause, not a jump of the clock: not tried
-- again once BeamNG.Earth has said no. Never while the clock is paused (BeamNG.Earth's clock would run on from it under
-- the menu): put off until it runs. Without the hooks, or a clock or weather someone else set (a BeamMP server's), the
-- player's own sky and weather are left alone.
local function realWorldOn() return settings.get('realWorld') ~= false end
local hooksSaid = false

local function mpOff()
  local ok, on = pcall(earth.inMultiplayer)
  return ok and on == true
end

local function setWorld(off, resync)
  local w = (not off and R and realWorldOn() and not mpOff()) and weatherOf(weatherItem(R)) or nil
  if off or not R or not realWorldOn() or mpOff() or not (timed() or w) then
    -- (ours given back: earthAdapter never touches a clock or weather it did not set)
    if world or off then pcall(earth.clearScene) end
    world, worldDue, worldFailed = nil, false, false
    return
  end
  local okH, why = earth.hasSceneHooks()
  if not okH then
    if not hooksSaid then
      hooksSaid = true
      log('W', logTag, "rally: BeamNG.Earth's clock and weather hooks are not there (" .. tostring(why)
        .. "): the player's own sky and weather")
    end
    return
  end
  if resync and worldFailed then return end
  if timed() and clockPausedNow() then worldDue = true return end
  worldDue = false
  local hours = timed() and (R.clock.t % 86400) / 3600 or nil
  -- (bug sweep 19) and the rally's date and zone offset, so the sun is the rally day's
  local date
  if hours then
    local y, mo, d = wt.parts(R.clock.t)
    local pl = placeOf(R)
    date = { year = y, month = mo, day = d, utcOffset = wt.utcOffset(R.tz, R.clock.t, pl and pl.lon) / 3600 }
  end
  local okC, set, no = pcall(earth.setScene, hours and { hours = hours, date = date } or nil, w)
  world = { t = timed() and R.clock.t or nil, real = realT }
  if okC and set then
    worldFailed = false
    local ww = M.weatherWord(w)
    log('I', logTag, string.format("rally: BeamNG.Earth's clock %s, weather %s",
      timed() and wt.hm(R.clock.t) or 'its own', ww and (ww.text .. (ww.tempC and (', ' .. ww.tempC .. ' C') or ''))
      or "the player's own"))
  elseif not worldFailed then
    worldFailed = true
    log('W', logTag, "rally: BeamNG.Earth's clock and weather not set (" .. tostring(okC and no or set)
      .. "); tried again at the clock's next jump")
  end
end
M._setWorld = setWorld

-- (the mod loaded or the level started with no rally running: a clock or weather of ours left set -- a crash, a
-- reload mid-rally -- given back to the player's own)
function M.clearStrayWorld()
  if R then return false end
  -- (a single stage's weather pick, plan G: set on purpose, given back by the runner)
  local sw = package.loaded['earthRally/stageWeather']
  if sw and sw.isOn() then return false end
  local okS, set = pcall(earth.sceneSet)
  if not (okS and set) then pcall(earth.dropSceneWraps) return false end
  pcall(earth.clearScene)
  world, worldDue, worldFailed = nil, false, false
  log('I', logTag, "rally: BeamNG.Earth's clock or weather left set with no rally running: given back")
  return true
end

-- The due time at the next stage's time control (local), or nil. Ahead of the next stage, only a due time the
-- schedule fixes (from a stop's out time): one counted from a stage's time out is not known until that stage is done.
-- (additions B) The stop the rally is at, not yet checked in: due at its "in" control from the stage just done.
local function dueAt(i)
  if not timed() then return nil end
  if i < R.pos then return nil end
  local here = R.order[i]
  if here and here.kind ~= 'stage' then
    if i ~= R.pos or rally.isServiced(R) then return nil end
    return rally.dueFor(R, i)
  end
  local nx = select(2, rally.nextStage(R))
  if i ~= nx then
    local it, prev = R.order[i], R.order[i - 1]
    if not (it and prev and prev.kind ~= 'stage' and prev.outT and it.outT == prev.outT) then return nil end
  end
  return rally.dueFor(R, i)
end
M._dueAt = function(i) return dueAt(i) end

-- (interface 4) The road section being driven: { label, due, leftS, distM, late, penaltyS }, nil when none is timed.
-- leftS: to the start of the due minute (negative once in it or past it); late: whole minutes past it.
local tdCache = { key = nil, v = nil }
local frameN = 0
local function transitDueNow()
  if not timed() or prep or move or R.done or rally.over(R) then return nil end
  local it, i = rally.current(R), R.pos
  -- (additions B: driving to a stop is a road section too, timed to its "in" control)
  if toStop then
    if not (it and it.kind ~= 'stage' and toStop.item == it) or runLiveAny() then return nil end
  elseif not (it and it.kind == 'stage') or runLiveAny() then
    return nil
  end
  local dueT = dueAt(i)
  if not dueT then return nil end
  local t = R.clock.t
  local late = math.max(0, math.floor(t / 60) - math.floor(dueT / 60))
  -- (additions B, choice 3) driving to a stop that charges early, the car early: the line says to wait short of the
  -- board (no wait card at a stop)
  local early = toStop ~= nil and math.floor(t / 60) < math.floor(dueT / 60) and settings.get('earlyPenalty') == true
    and not rally.earlyFree(R, it) and type(toStop.distM) == 'number' and toStop.distM <= runner.STOP_HINT_M or nil
  local label, distM
  if toStop then
    label, distM = it.label .. (it.name and (' · ' .. it.name) or ''), toStop.distM
  else
    local ap = runner.approachInfo()
    label, distM = it.ss .. ' ' .. tostring(stageName(it)), ap and ap.distM or nil
  end
  -- (now: the rally's clock, notes-rally-loop 7)
  return { label = label, now = wt.hm(t), due = wt.hm(dueT), dueT = dueT, leftS = dueT - t,
    distM = distM, late = late, penaltyS = late * (R.lateSPerMin or rally.LATE_S_PER_MIN), early = early }
end
-- (asked three or four times a frame -- the Messages line, the stream, the runner's frame and its keys: worked out
-- once a frame, again only if the clock or where the rally is moved in between)
function M.transitDue()
  local key = string.format('%d|%s|%s|%s|%s|%s|%s', frameN, tostring(R), tostring(R and R.pos),
    tostring(R and R.clock and R.clock.t), tostring(prep), tostring(move), tostring(toStop))
  if tdCache.key ~= key then tdCache.key, tdCache.v = key, transitDueNow() end
  return tdCache.v
end
runner.transitDueSource = function() return M.transitDue() end

------------------------------------------------------------------------------------------ the save

local function pathOf(id) return M.DIR .. tostring(id) .. '.json' end

function M.readFile(id)
  local p = pathOf(id)
  local ok, t = pcall(function() return FS:fileExists(p) and jsonReadFile(p) or nil end)
  if not (ok and type(t) == 'table' and t.format == M.FORMAT) then return { format = M.FORMAT, finished = {} } end
  if type(t.finished) ~= 'table' then t.finished = {} end
  if t.current ~= nil and not rally.valid(t.current) then t.current = nil end
  return t
end

-- (through a temporary file, so a save cut short leaves the last one whole: events.saveMatched's way)
local function writeFile(id, t)
  local p = pathOf(id)
  if not FS:directoryExists(M.DIR) then pcall(FS.directoryCreate, FS, M.DIR) end
  local tmp = p .. '.part'
  if type(FS.renameFile) == 'function' then
    jsonWriteFile(tmp, t, true)
    local ok, done = pcall(FS.renameFile, FS, tmp, p)
    if ok and done ~= false then return true end
    pcall(FS.removeFile, FS, tmp)
  end
  return jsonWriteFile(p, t, true)
end

local function copy(x)
  if type(x) ~= 'table' then return x end
  local o = {}
  for k, v in pairs(x) do o[k] = copy(v) end
  return o
end

local function itemLabel(it)
  if not it then return nil end
  if it.kind == 'stage' then return it.ss end
  return it.label
end

local function save()
  if not R then return end
  local t = M.readFile(R.eventId)
  R.savedLabel = itemLabel(rally.current(R)) or R.savedLabel
  t.current = copy(R)
  savedResults = t.current.results
  t.current.savedAt = os.date('!%Y-%m-%dT%H:%M:%SZ')
  t.loop = nil
  loop = { results = {} }
  writeFile(R.eventId, t)
end

-- Realistic only: the loop's times written as they happen, so leaving mid-loop is no free restart (rally.replayLoop
-- on resume). The car is not kept: the game saves only at a service.
local function saveLoop()
  if not (R and R.mode == 'realistic' and loop) then return end
  local t = M.readFile(R.eventId)
  t.loop = copy(loop)
  -- (a timed rally: the road penalties and the clock since the save, so a leave mid-loop keeps them)
  if timed() then t.loop.road, t.loop.clock, t.loop.lastOut = copy(R.road), R.clock.t, R.lastOut end
  writeFile(R.eventId, t)
end

-- A rally saved and not finished: the rally page's Continue card. { at, next, mode, class, savedAt, done } or nil.
function M.saved(id)
  local t = M.readFile(id)
  local r = t.current
  if not r then return nil end
  local it = rally.current(r)
  local nx = rally.nextStage(r)
  local at = it and it.kind ~= 'stage' and (it.kind == 'start' and 'the start' or it.label) or (nx and nx.ss) or 'the start'
  return { mode = r.mode, class = r.class, savedAt = r.savedAt, at = at, next = nx and nx.ss or nil,
    done = #rally.doneStages(r) }
end

function M.finishedList(id) return M.readFile(id).finished end

------------------------------------------------------------------------------------------ BeamNG's own recovery

function M.block(on)
  local af = rawget(_G, 'core_input_actionFilter')
  if not (af and af.setGroup and af.addAction) then
    if on then log('W', logTag, 'rally: the game has no action filter here; its own recovery stays on') end
    blocked = false
    return false
  end
  local mode = R and R.mode or nil
  if on and blocked == mode then return true end      -- (off is always sent: a reload must never leave it blocked)
  local ok, err = pcall(function()
    af.setGroup(M.FILTER, M.blockedFor(mode))
    af.addAction(0, M.FILTER, on == true)
  end)
  if not ok then log('E', logTag, 'rally: action filter: ' .. tostring(err)) return false end
  blocked = on == true and (mode or true) or false
  -- (notes-rally-loop 4) the slow-motion keys are blocked: a rally started or resumed in slow motion runs at normal
  -- speed, or the player could never leave it
  if on then M.normalSpeed() end
  log('I', logTag, 'rally: BeamNG\'s own recovery ' .. (blocked and 'blocked' or 'back'))
  return true
end
function M.blocked() return blocked ~= false end

function M.normalSpeed()
  local sta = rawget(_G, 'simTimeAuthority')
  if type(sta) == 'table' and sta.set then
    local okG, cur = pcall(function() return sta.get and sta.get() end)
    if okG and cur and math.abs(cur - 1) < 1e-6 then return false end
    pcall(sta.set, 1)
    log('I', logTag, 'rally: game speed back to normal')
    return true
  end
  local be_ = rawget(_G, 'be')
  if be_ and be_.setSimulationTimeScale then pcall(be_.setSimulationTimeScale, be_, 1) return true end
  return false
end

------------------------------------------------------------------------------------------ traffic on road sections

-- (the owner, 2026-11-19: "an option that lets you enable traffic or not before you start a rally ... just for during
-- transits") The start screen's "Traffic on road sections": R.traffic = 'on' | 'off'.
--   On   the world's traffic left exactly as it is on the road sections and at the stops: BeamNG.Earth spawns its own
--        regional traffic and spawns it again as the region changes (the game's stock traffic set up here would be
--        the wrong cars, and a hitch). A world started with no traffic gets BeamNG.Earth's started for the rally
--        and taken away after (trafficSpawn). Each stage still clears it and puts it back as it ends (runner
--        trafficOff / trafficOn).
--   Off  the game's traffic held at an active amount of 0 for the whole rally, transits included (runner's
--        trafficHoldAt0, as it holds it for a stage: BeamNG.Earth's teleport hold and adaptive traffic both leave a 0
--        set by someone else alone), the player's amount given back when the rally ends or is left. The amount is
--        also kept in the settings (rallyTrafficStash) until it is given back, so a Lua reload does not lose it.
--   nil  a save from before the choice: the world left alone, as On (as it was before).
-- The start screen's default is the player's last pick (settings rallyTraffic), else the world's: On when its
-- traffic is running. Parked cars are not traffic: as before, cleared for each stage only.
M.TRAFFIC_HOLD_S = 1
local traffic = nil    -- the rally's traffic: { mode = 'on' | 'off', t, stash = { traffic = the player's amount } }
local TRAFFIC_ONLY = { traffic = true }

-- Is the world's traffic running (on, or on its way)?
function M.worldTraffic()
  local g = rawget(_G, 'gameplay_traffic')
  if type(g) ~= 'table' or not g.getState then return false end
  local ok, st = pcall(g.getState)
  return ok and st ~= nil and st ~= 'off'
end

-- The start screen's pick: the player's last, else the world's.
function M.trafficChoice()
  local last = settings.get('rallyTraffic')
  if last == 'on' or last == 'off' then return last end
  return M.worldTraffic() and 'on' or 'off'
end

local function stashSaved()
  local v = settings.get('rallyTrafficStash')
  return type(v) == 'number' and v or nil
end

local function trafficHold()
  if not (traffic and traffic.mode == 'off') then return end
  local ok, kept = pcall(runner.trafficHoldAt0, traffic.stash, TRAFFIC_ONLY, 'off for the rally')
  if ok and kept and traffic.stash.traffic ~= nil then pcall(settings.set, 'rallyTrafficStash', traffic.stash.traffic) end
end

-- (notes-rally-loop 2) On with no traffic running: BeamNG.Earth's own regional traffic started for the rally, as its
-- level start does with traffic on (its navgraph's choice.traffic and its start; the stock game's traffic only when
-- BeamNG.Earth's is not there), and taken away when the rally ends. Returns true when started.
local function trafficSpawn()
  local g = rawget(_G, 'gameplay_traffic')
  if type(g) ~= 'table' or not g.setupTraffic then return false end
  local ng = rawget(_G, 'beamngEarth_navgraph')
  if type(ng) == 'table' and type(ng.choice) == 'table' and type(ng._startTraffic) == 'function' then
    local was = ng.choice.traffic
    ng.choice.traffic = true
    local ok = pcall(ng._startTraffic)
    if ok and M.worldTraffic() then return true, was end
    ng.choice.traffic = was
  end
  local ok = pcall(g.setupTraffic, -1)
  return ok and M.worldTraffic(), nil
end
-- (the game's deleteVehicles leaves its state 'on' until a frame later: its onTrafficStopped hook at once, so a start
-- straight after, as on Continue, sees none. Still spawning: the cars would arrive after the delete, so the state is
-- left as it is and the delete done again once they are on, for up to TRAFFIC_LATE_S; a rally starting meanwhile
-- takes them as its own. Loading: stopped at once, nothing comes.)
M.TRAFFIC_LATE_S = 30
local lateDelete = nil    -- { t = seconds left, choiceWas }
local function trafficState(g)
  local okS, st = pcall(function() return g and g.getState and g.getState() end)
  return okS and st or nil
end
local function trafficDelete(choiceWas)
  local g = rawget(_G, 'gameplay_traffic')
  if type(g) ~= 'table' then return end
  if g.deleteVehicles then pcall(g.deleteVehicles) end
  if trafficState(g) == 'spawning' then
    lateDelete = { t = M.TRAFFIC_LATE_S, choiceWas = choiceWas }
    return
  end
  local ext = rawget(_G, 'extensions')
  if type(ext) == 'table' and type(ext.hook) == 'function' then pcall(ext.hook, 'onTrafficStopped')
  elseif g.onTrafficStopped then pcall(g.onTrafficStopped) end
end
local function trafficUnspawn(t)
  local ng = rawget(_G, 'beamngEarth_navgraph')
  if t.choiceWas ~= nil and type(ng) == 'table' and type(ng.choice) == 'table' then ng.choice.traffic = t.choiceWas end
  trafficDelete(t.choiceWas)
end
local function lateDeleteTick(dt)
  if not lateDelete then return end
  lateDelete.t = lateDelete.t - (dt or 0)
  local st = trafficState(rawget(_G, 'gameplay_traffic'))
  if st == 'on' then
    lateDelete = nil
    trafficDelete()
    log('I', logTag, 'rally: the traffic that finished spawning after the rally taken away')
  elseif lateDelete.t <= 0 or st ~= 'spawning' then
    lateDelete = nil
  end
end
local function spawnedWord(was) return was == true and 'on' or was == false and 'off' or 'none' end

local function trafficStart()
  if not R or traffic then return end
  traffic = { mode = R.traffic == 'off' and 'off' or 'on', t = 0, stash = {} }
  if traffic.mode == 'on' then
    local kept = settings.get('rallyTrafficSpawned')
    if lateDelete and R.traffic == 'on' and M.worldTraffic() then
      -- (Continue while the rally's traffic was still spawning: still the rally's)
      traffic.spawned, traffic.choiceWas = true, lateDelete.choiceWas
      lateDelete = nil
      local ng = rawget(_G, 'beamngEarth_navgraph')
      if traffic.choiceWas ~= nil and type(ng) == 'table' and type(ng.choice) == 'table' then ng.choice.traffic = true end
      pcall(settings.set, 'rallyTrafficSpawned', spawnedWord(traffic.choiceWas))
      log('I', logTag, 'rally: traffic on road sections: the one started for the rally, kept')
    elseif kept ~= false and kept ~= nil and M.worldTraffic() then
      -- (started by this rally before a Lua reload: still ours to take away)
      traffic.spawned = true
      if kept == 'on' then traffic.choiceWas = true elseif kept == 'off' then traffic.choiceWas = false end
      log('I', logTag, 'rally: traffic on road sections: the one started for the rally, kept')
    elseif not M.worldTraffic() and R.traffic == 'on' then
      local ok, was = trafficSpawn()
      if ok then
        traffic.spawned, traffic.choiceWas = true, was
        pcall(settings.set, 'rallyTrafficSpawned', spawnedWord(was))
      else
        runner.say('Traffic could not be started for the rally.', 5, 'warning')
      end
      log('I', logTag, 'rally: traffic on road sections: ' .. (ok and 'started for the rally' or 'could not be started'))
    else
      log('I', logTag, "rally: traffic on road sections: the world's own, left as it is" ..
        (R.traffic == nil and ' (a save from before the choice)' or ''))
    end
  else
    -- (a Lua reload during a rally left the player's amount here)
    traffic.stash.traffic = stashSaved()
    log('I', logTag, 'rally: no traffic for the rally')
    trafficHold()
  end
end

-- The player's traffic as it was: the amount back (only where it is still our 0). Also with none under way, for an
-- amount a Lua reload left in the settings.
local function trafficEnd()
  local t = traffic
  traffic = nil
  local kept = settings.get('rallyTrafficSpawned')
  if (t and t.spawned) or (kept ~= false and kept ~= nil) then
    local was = nil
    if kept == 'on' then was = true elseif kept == 'off' then was = false end
    trafficUnspawn(t and t.spawned and t or { choiceWas = was })
    pcall(settings.set, 'rallyTrafficSpawned', false)
    log('I', logTag, 'rally: the traffic started for the rally taken away')
  end
  local amount = t and t.stash and t.stash.traffic
  if amount == nil then amount = stashSaved() end
  if amount ~= nil then
    pcall(runner.trafficGiveBack, { traffic = amount })
    log('I', logTag, "rally: the player's traffic back (" .. tostring(amount) .. ')')
  end
  if stashSaved() ~= nil then pcall(settings.set, 'rallyTrafficStash', false) end
end
function M.trafficState() return traffic end

------------------------------------------------------------------------------------------ the car

-- The car the player is in: { name, drivetrain } (the game's vehicle details), or nil.
function M.car()
  local veh = getPlayerVehicle and getPlayerVehicle(0)
  if not veh then return nil end
  local out = { name = 'your car' }
  local cv = rawget(_G, 'core_vehicles')
  if cv and cv.getCurrentVehicleDetails then
    local ok, d = pcall(cv.getCurrentVehicleDetails)
    if ok and type(d) == 'table' then
      local cfg = type(d.configs) == 'table' and d.configs or {}
      local model = type(d.model) == 'table' and d.model or {}
      local brand = cfg.Brand or model.Brand
      local nm = cfg.Name or model.Name
      if nm then out.name = (brand and not tostring(nm):find(tostring(brand), 1, true)) and (brand .. ' ' .. nm) or nm end
      out.drivetrain = cfg.Drivetrain or model.Drivetrain
      if type(out.drivetrain) == 'table' then out.drivetrain = out.drivetrain[1] end
      -- (the model and its setup: what the game spawns it from, so a saved rally can bring the car back itself)
      local cur = type(d.current) == 'table' and d.current or {}
      if type(cur.key) == 'string' then out.model = cur.key end
      if type(cur.config_key) == 'string' then out.config = cur.config_key
      elseif type(cur.pc_file) == 'string' and cur.pc_file:sub(-3) == '.pc' then out.config = cur.pc_file end
    end
  end
  return out
end

-- A saved rally from before cars were kept with their model and setup: given them once, from the car picked for it
-- (the same car by name). Returns ok, why.
-- The same car as a rally's: by model (and setup, when both have one) once the save has them; by name for a save from
-- before (names are translated and can change with a mod, so they are the fallback, not the rule).
function M.sameCar(saved, car)
  if type(saved) ~= 'table' or type(car) ~= 'table' then return true end
  if saved.model and car.model then
    return saved.model == car.model and (saved.config == nil or car.config == nil or saved.config == car.config)
  end
  return saved.name == nil or saved.name == 'your car' or saved.name == car.name
end

function M.setSavedCar(id, car)
  local t = M.readFile(id)
  if not t.current then return false, 'there is no rally saved for this one' end
  local want = type(t.current.car) == 'table' and t.current.car.name or nil
  if want == 'your car' then want = nil end   -- (M.car's name when the game gave none: any car will do)
  -- (an older save named only the model -- the player's own default car, or parts changed in game -- takes any
  --  setup of that model: its name is where the picked car's starts)
  local fits = want == nil or car.name == want or (type(car.name) == 'string' and car.name:sub(1, #want + 1) == want .. ' ')
  if not fits then
    return false, string.format('That is the %s: this rally was started in the %s.', tostring(car.name), want)
  end
  t.current.car = { name = car.name, model = car.model, config = car.config }
  writeFile(id, t)
  return true
end

-- The car put right where it stands (the game's own "Repair here": spawn.safeTeleport at its own place with
-- resetVehicle = true, core/recoveryPrompt.lua repairHere).
function M.repair()
  local veh = getPlayerVehicle and getPlayerVehicle(0)
  pcall(runner.keepDamage, false)
  local sp = rawget(_G, 'spawn')
  if not (veh and sp and sp.safeTeleport) then return false end
  local ok, err = pcall(function()
    local d = veh:getDirectionVector()
    sp.safeTeleport(veh, veh:getPosition(), quatFromDir(vec3(d.x, d.y, 0)), nil, nil, nil, nil, true)
  end)
  if not ok then log('E', logTag, 'rally: repair: ' .. tostring(err)) end
  return ok
end

------------------------------------------------------------------------------------------ the rally

function M.active() return R end
-- (tests only: a rally put in place as it would be after a start or a continue)
function M._setRally(r) R, wait, world, worldDue, worldFailed, skippedAt, skipFor = r, nil, nil, false, false, nil, nil end
function M.inRun()
  local r = runner.current()
  return R ~= nil and r ~= nil and r.inRally == true
end
local function runLive()
  local r = runner.current()
  return r ~= nil and r.inRally == true and r.state ~= 'finished' and r.state ~= 'failed'
end

local function load(id)
  ev = menu.findEvent(id)
  board = ev and events.boards(id) or nil
  return ev
end

local function stageOf(item) return item and select(2, menu.findStage(R and R.eventId or (ev and ev.id), item.stageId)) end
stageName = function(item)
  local s = R and stageOf(item)
  return s and s.name or item.stageId
end

-- Why a stage cannot be driven in a rally, or nil when it can (#30): no line on the roads, or a line with stretches
-- the map has no road for.
function M.stageProblem(eventId, stage)
  local line, kind = events.stageLine(eventId, stage.id, stage)
  -- (no line, or a stale one: recced as it is driven, where this BeamNG.Earth hands out the roads round the car)
  if not line then
    if require('earthRally/liveRecce').available() then return nil end
    return 'no line on the roads'
  end
  if kind == 'matched' and type(line.gaps) == 'table' then
    local gapM = 0
    for _, g in ipairs(line.gaps) do
      if type(g) == 'table' and type(g[1]) == 'number' and type(g[2]) == 'number' then gapM = gapM + (g[2] - g[1]) end
    end
    if gapM > M.GAP_HOLD_M then
      return string.format('%.1f km of its road is missing from the map', gapM / 1000), gapM
    end
  end
  return nil
end

-- The start screen's data: { name, canRun, why, car, class (guessed), classes, cancelled = ['SS8'...], stages,
-- days, services, crews, first, toRecce (stages with no line yet), heldOut (stages that cannot be driven), saved }.
function M.startInfo(id)
  local e = menu.findEvent(id)
  if not e then return { missing = true, id = id } end
  local car = M.car()
  local r = rally.canRun(e) and rally.new(e, { cancelled = 'all' }) or nil
  local days, svc, stages = {}, 0, 0
  local seen, toRecce, held = {}, 0, {}
  for _, it in ipairs(r and r.order or {}) do
    if it.kind == 'stage' then
      stages = stages + 1
      if it.day then days[it.day] = true end
      if not seen[it.stageId] then
        seen[it.stageId] = true
        local st = select(2, menu.findStage(id, it.stageId))
        if st then
          local why = M.stageProblem(id, st)
          -- (no stage is recced before the rally any more: one that cannot be recced as it is driven is held out)
          if why == 'no line on the roads' and M.PREP_RECCE then toRecce = toRecce + 1
          elseif why then held[#held + 1] = { name = st.name, why = why } end
        end
      end
    elseif it.kind == 'service' and not it.final then svc = svc + 1 end   -- (the final service is the finish)
  end
  local nd = 0
  for _ in pairs(days) do nd = nd + 1 end
  local b = events.boards(id)
  local crews = {}
  for _, p in ipairs(b and b.passes or {}) do
    for _, row in ipairs(rally.field(b, p.ss) or {}) do crews[row.key] = true end
  end
  local nCrews = 0
  for _ in pairs(crews) do nCrews = nCrews + 1 end
  -- (plan E, the start screen's note: 'stored' (the stages' weather is in the pack), 'none' (no stored weather: the
  -- player's own), 'noHooks' (this BeamNG.Earth cannot set the time and weather); nil: nothing to say -- the setting
  -- off, or an untimed rally with no stored weather)
  local weather = nil
  local stored = false
  for _, it in ipairs(r and r.order or {}) do
    if it.kind == 'stage' and type(it.weather) == 'table' then stored = true break end
  end
  if r and settings.get('realWorld') ~= false and (r.timed or stored) then
    if not earth.hasSceneHooks() then weather = 'noHooks' elseif stored then weather = 'stored' else weather = 'none' end
  end
  return { id = id, name = e.name, canRun = r ~= nil, why = (not r) and 'This rally has no event file, so it ' ..
      'cannot be run as a full rally.' or nil,
    car = car, class = car and rally.guessClass(car.drivetrain) or 'L4WD', classes = rally.CLASSES,
    cancelled = rally.cancelledPasses(e), stages = stages, days = nd, services = svc, crews = nCrews,
    start = type(e.rallyStart) == 'table' and e.rallyStart.name or nil, toRecce = toRecce, heldOut = held,
    saved = M.saved(id), inProgress = R and R.eventId or nil,
    -- (interface 7: a timed rally's real start; plan E: its weather note)
    startsAt = M.startsAt(r), weather = weather,
    -- (Traffic on road sections: the pick to show, and whether the world has traffic -- On with none: a note)
    traffic = { pick = M.trafficChoice(), world = M.worldTraffic() } }
end

-- A timed rally's start for the start screen: { text = 'Fri 6 Feb 2026, 18:00 local', light = 'night' | 'dusk' |
-- 'day' | 'dawn' (the sun's height at the start's place, nil without one) }, nil untimed.
function M.startsAt(r)
  if not (r and r.timed and r.clock and r.clock.t) then return nil end
  local pl = placeOf(r)
  return { text = wt.startText(r.clock.t), light = pl and wt.light(r.clock.t, r.tz, pl.lat, pl.lon) or nil }
end

------------------------------------------------------------------------------------------ getting the stages ready

-- The stages still to come that have no line yet, once each (main.lua runs the auto recce on them). None now: a
-- stage with no line is recced as it is driven (liveRecce.lua), so a rally starts at once (the owner, 2026-11-30).
-- One that cannot be (no road graph in this BeamNG.Earth) is held out by prepDone, as before.
M.PREP_RECCE = false
local function needingRecce()
  local out, seen = {}, {}
  if not M.PREP_RECCE then return out end
  for i = R.pos, #R.order do
    local it = R.order[i]
    if it.kind == 'stage' and not seen[it.stageId] then
      seen[it.stageId] = true
      local st = stageOf(it)
      if st and not events.stageLine(R.eventId, st.id, st) then out[#out + 1] = st end
    end
  end
  return out
end

-- Every stage still to come that cannot be driven taken out of the rally (rally.holdOut). Returns the names held out.
local function holdOutBad()
  local names, seen = {}, {}
  for i = #R.order, R.pos, -1 do
    local it = R.order[i]
    if it and it.kind == 'stage' and not seen[it.stageId] then
      seen[it.stageId] = true
      local st = stageOf(it)
      local why
      if st then why = M.stageProblem(R.eventId, st) else why = 'not on this computer any more' end
      if why then
        rally.holdOut(R, it.stageId, why)
        table.insert(names, 1, (st and st.name or it.stageId) .. ' (' .. why .. ')')
        log('I', logTag, 'rally: ' .. tostring(st and st.name or it.stageId) .. ' held out: ' .. why)
      end
    end
  end
  return names
end

local finish     -- (below)

-- The prep as main.lua sees it: the next stage to run the auto recce on, or nil when the list is done.
function M.prepNext()
  if not (R and prep) then return nil end
  prep.i = prep.i + 1
  prep.current = prep.list[prep.i]
  return prep.current, prep.i, #prep.list
end
function M.preparing() return prep end
function M.moving() return move end

-- The time card's tracker while the stages are got ready (#34): { i, of, name, stages = [{ ss, name, km, state =
-- 'done' | 'failed' | 'now' | 'wait' }], have = [SS of the stages with a line already] }. main.lua adds the stage in
-- progress's detail (its auto recce: going, downloading, window x of y).
function M.prepInfo()
  if not prep then return nil end
  if not ev and R then load(R.eventId) end
  local out = { i = prep.i, of = #prep.list, name = prep.current and prep.current.name, stages = {} }
  for k, st in ipairs(prep.list) do
    local state = 'wait'
    if k < prep.i then
      state = events.stageLine(R.eventId, st.id, st) and 'done' or 'failed'
    elseif k == prep.i then state = 'now' end
    out.stages[k] = { ss = ev and menu.ssLabel(ev, st.id) or nil, name = st.name,
      km = st.lengthM and math.floor(st.lengthM / 100 + 0.5) / 10 or nil, state = state }
  end
  return out
end
-- main.lua: every stage on the list tried (or Stop pressed: 1.7.2). The rally goes on. Returns the stages held out
-- (a count) and whether that left none to drive and ended the rally, for Stop's message.
function M.prepDone()
  if not (R and prep) then return 0, false end
  local thenDo = prep.thenDo
  prep = nil
  local held = holdOutBad()
  if #held > 0 then
    say(table.concat(held, '; '), 10, 'warning', #held == 1 and 'Held out of the rally' or (#held .. ' stages held out'))
  end
  if rally.over(R) then
    say('No stage left in this rally can be driven on this computer.', 8, 'warning', R.name)
    -- (stages already driven: the rally finished with them, scored; none: nothing to keep)
    if next(R.results or {}) then
      finish()
      if M.ui.openCard then M.ui.openCard() end
    else M.quit() end
    return #held, true
  end
  if thenDo then thenDo() end
  return #held, false
end

-- Get the stages ready, then thenDo(). With nothing to recce, at once.
local function getReady(thenDo)
  local list = needingRecce()
  if #list == 0 then
    prep = { list = {}, i = 0, thenDo = thenDo }
    M.prepDone()
    return
  end
  prep = { list = list, i = 0, thenDo = thenDo }
  log('I', logTag, string.format('rally: %d stage(s) to get ready with the auto recce', #list))
  say(string.format('The auto recce makes the line of %d %s: you are taken to each one.', #list,
    #list == 1 and 'stage' or 'stages'), 8, 'info', 'Getting the stages ready')
end

------------------------------------------------------------------------------------------ the stops on the map

local function gpsOff() pcall(earth.gpsClear) end

-- (service parks) The stop at R.pos's park: its key, and whether it is the one put down.
local function parkKey(i) return R and (tostring(R.eventId) .. ':' .. tostring(i or R.pos)) or nil end
local function parkUp(i) return R ~= nil and parkSite.up() and parkSite.key() == parkKey(i) end
M._parkKey = parkKey

-- (#68) The stop's board and tent (props' 'service' site) at its place, put down as the car comes near: on the nearest
-- road (props.roadAt), along it. Not set again for the stop it is already for.
local function stopSite(it)
  if not (it and it.place and it.place.lat) then return end
  if parkUp() then return end       -- (its service park is down: its own boards and tents)
  local s = props.site('service')
  if s and s.lat == it.place.lat and s.lon == it.place.lon and not s.left then return end
  s = props.setSite('service', it.place.lat, it.place.lon, nil)
  s.rally = true
end
-- (left: taken away by distance once the car has driven off, runner's sitesTick)
local function leaveStopSite()
  local s = props.site('service')
  if s then s.left = true end
  parkSite.leave()
end

-- The park for the stop the rally is at (it): its place, the field's cars there (those with a time on the next
-- stage, else the one before), and where they come from (the stage before's stop) and go to (the next one's time
-- control), so its ways in and out face the roads they drive.
local function parkFor(it)
  if not (R and it and it.place and it.place.lat) then return end
  if it.kind == 'start' then return end         -- (the services, overnights and the finish: not the start)
  local i = R.pos
  local prevSt, nextSt
  for k = i - 1, 1, -1 do local o = R.order[k] if o and o.kind == 'stage' then prevSt = o break end end
  for k = i + 1, #R.order do local o = R.order[k] if o and o.kind == 'stage' then nextSt = o break end end
  local from, to = {}, {}
  local ps = prevSt and stageOf(prevSt)
  if ps then
    local c = ps.controls or {}
    local e = c.stop or c.ff
    if not (e and e.lat) and ps.line and #ps.line > 0 then e = { lat = ps.line[#ps.line][1], lon = ps.line[#ps.line][2] } end
    if e and e.lat then from[1] = { lat = e.lat, lon = e.lon } end
  end
  local ns = nextSt and stageOf(nextSt)
  if ns then
    local lat, lon = runner.arrivalPoint(ns)
    if lat then to[1] = { lat = lat, lon = lon } end
  end
  local cars
  local okB, b = pcall(events.boards, R.eventId)
  for _, st in ipairs({ nextSt or false, prevSt or false }) do
    if not cars and st and okB and b then
      local okF, f = pcall(rally.field, b, st.ss)
      if okF and type(f) == 'table' and #f > 0 then cars = #f end
    end
  end
  parkSite.want({ key = parkKey(i), place = it.place, cars = cars, from = from, to = to })
end
M._parkFor = function(it) return parkFor(it) end

-- (service parks) The car set down in its bay, facing the way out of it: true when there is a park to do it in.
local function placeInBay()
  if not parkUp() then return false end
  local pos, dir = parkSite.bayPose()
  local veh = getPlayerVehicle and getPlayerVehicle(0)
  if not (pos and veh) then return false end
  local okC, placed = pcall(function()
    local p = veh:getPosition()
    local z = pos.z or props._ground(pos.x, pos.y, p.z)
    return runner.placeCar(veh, { x = pos.x, y = pos.y, z = z + runner.RECOVER_UP_M }, { x = dir.x, y = dir.y, z = 0 })
  end)
  local ok = okC and placed == true
  if ok then log('I', logTag, 'rally: set down in the service park\'s bay') end
  return ok
end

-- (service parks) The GPS into the stop: through its Service in boards to the bay once its park is down, else to its
-- point.
local function stopGps(ts)
  local it = ts.item
  local name = it.place and it.place.name or it.label
  if parkUp() then
    local st = parkSite.stops()
    if st and st.inAt and st.bay then
      local pts = {}
      if not ts.inT then pts[#pts + 1] = { lat = st.inAt.lat, lon = st.inAt.lon, name = name .. ' service in' } end
      pts[#pts + 1] = { lat = st.bay.lat, lon = st.bay.lon, name = name }
      local okR, res = pcall(earth.gpsRoute, pts)
      if okR and res == true then return end
      -- (no routes on this BeamNG.Earth: straight to the bay, where the stop is done)
      local okS, set = pcall(earth.gpsSet, st.bay.lat, st.bay.lon, name)
      if okS and set ~= false then return end
    end
  end
  pcall(earth.gpsSet, ts.lat, ts.lon, name)
end
-- The car's distance to the stop's board (game coordinates), or nil while its props are not down.
local function boardM(p)
  local b = props.sitePoint('service')
  if not (b and p and p.lat) then return nil end
  local x, y = earth.toGame(p.lat, p.lon, 0)
  if not x then return nil end
  return math.sqrt((x - b.x) ^ 2 + (y - b.y) ^ 2)
end

-- At the stop the rally is at (the car there): repaired, the rally saved, the time card up. driven: the car drove in
-- and stopped at its board (or near it, the time card's button) -- then, with a due time known, it is checked in at
-- the stop's "in" control first, so the save at the service holds it. A teleport (a Realistic recovery, a stop with no
-- place, a move) checks nothing in. No wait at a stop: the clock jumps to the out time anyway.
local function arrive(driven, inT)
  move, toStop = nil, nil
  if not R then return end
  local it = rally.current(R)
  if not it or it.kind == 'stage' then return end
  if runner.current() and not runLive() then pcall(runner.abort, true) end
  gpsOff()
  -- (service parks: reached before its park was down -- the single board and tent then, and no park put down round
  -- the car afterwards)
  if parkSite.working() then parkSite.clear() end
  stopSite(it)
  local key = 'stop' .. R.pos
  if driven and timed() and not (type(R.road) == 'table' and R.road[key]) then
    local dueT = dueAt(R.pos)
    -- (a park's: checked in as the car passed its Service in boards, before it drove round to its bay)
    if dueT then M.checkIn(it, nil, math.min(inT or R.clock.t, R.clock.t), dueT, key) end
  end
  if it.final then
    -- (#71: checked in at the final service: the rally is done here, kept as finished)
    rally.serviced(R)
    rally.serviceOut(R)
    finish()
    leaveStopSite()
    log('I', logTag, 'rally: at the final service, the rally is over')
    if M.ui.openCard then M.ui.openCard() end
    return
  end
  M.repair()
  rally.serviced(R)
  save()
  log('I', logTag, 'rally: at ' .. tostring(it.label) .. (it.name and (' (' .. it.name .. ')') or ''))
  if M.ui.openCard then M.ui.openCard() end
end

-- The car taken to the stop the rally is at (a teleport to its place; with none, it is done where the car is).
-- skip (M.skipTransit): checked in there once the car is in, as if driven in; a teleport that fails is no arrival
-- then (false, why). Else arrive() -- nothing checked in.
local driveToStop          -- (below)
-- (bug sweep A4, as #79 at a stage's start) After a skip's teleport the car is on the stop's raw point, turned as it
-- was: set down on the road there, facing the way it would have driven in (from where it was toward the stop); with no
-- road on the map there yet, turned that way where it stands. from: { lat, lon } before the teleport.
local function faceIntoStop(it, from)
  if placeInBay() then return end
  if not (from and it.place and it.place.lat) then return end
  local veh = getPlayerVehicle and getPlayerVehicle(0)
  if not veh then return end
  local ok, how = pcall(function()
    local fx, fy = earth.toGame(from.lat, from.lon, 0)
    local sx, sy = earth.toGame(it.place.lat, it.place.lon, 0)
    if not (fx and sx) then return 'no place on the map' end
    local dir = { x = sx - fx, y = sy - fy, z = 0 }
    if dir.x * dir.x + dir.y * dir.y < 1 then return 'there already' end
    local p = veh:getPosition()
    local spot = props.roadAt(p.x, p.y, dir, runner.TRANSIT_RECOVER_M)
    if spot then
      local z = spot.z or p.z
      runner.placeCar(veh, { x = spot.x, y = spot.y, z = z + runner.RECOVER_UP_M }, { x = spot.dx, y = spot.dy, z = 0 })
      return 'on the road, facing in'
    end
    runner.placeCar(veh, { x = p.x, y = p.y, z = p.z + 0.3 }, dir)
    return 'turned toward the stop only'
  end)
  log('I', logTag, 'rally: set down at ' .. tostring(it.label) .. ': ' .. tostring(ok and how or ('failed: ' .. tostring(how))))
end
local function goToStop(skip)
  local it = R and rally.current(R)
  if not it or it.kind == 'stage' then return false end
  local from = nil
  if skip then
    local okP, pose = pcall(earth.pose)
    if okP and pose and pose.lat then from = { lat = pose.lat, lon = pose.lon } end
  end
  local done = skip and function() faceIntoStop(it, from) skipClock() arrive(true) end
    or function() placeInBay() arrive() end
  parkFor(it)
  toStop = nil
  runner.disarmApproach('the rally moved on')
  if runner.current() then pcall(runner.abort, true) end
  if not (it.place and it.place.lat) then done() return true end
  -- (#80: a skip is no repair: the teleport keeps the damage; a service then mends it on arrival, as if driven in)
  pcall(runner.keepDamage, skip and true or false)
  local ok, why = earth.teleport(it.place.lat, it.place.lon, it.place.name or it.label)
  if not ok then
    log('W', logTag, 'rally: could not go to ' .. tostring(it.label) .. ': ' .. tostring(why))
    if skip then driveToStop() return false, 'Could not take the car there.' end
    done()
    return true
  end
  move = { item = it, t = 0, ready = 0, thenDo = done, parkT = 0 }
  -- (the page stays up on a loading screen until the car is there and the world round it is in: #49)
  if M.ui.loading then M.ui.loading('move', it) elseif M.ui.closeMenu then M.ui.closeMenu() end
  return true
end

-- A service driven to: the GPS set to its place, done once the car is stopped at its board (M.update).
driveToStop = function()
  local it = R and rally.current(R)
  if not (it and it.kind ~= 'stage' and it.place and it.place.lat) then return goToStop() end
  toStop = { item = it, lat = it.place.lat, lon = it.place.lon, t = 0 }
  stopSite(it)
  parkFor(it)
  stopGps(toStop)
  log('I', logTag, 'rally: transit to ' .. tostring(it.label))
  return true
end

-- The next stage driven to: the GPS to its time control, and its run loaded as the car arrives (runner.armApproach).
local function armTransit()
  local it = R and rally.current(R)
  if not (it and it.kind == 'stage') then return false, 'the rally is not on its way to a stage' end
  if not ev then load(R.eventId) end
  local stage = stageOf(it)
  if not stage then return false, it.ss .. ': that stage is not on this computer any more' end
  local lat, lon, kind = runner.arrivalPoint(stage)
  if not lat then return false, it.ss .. ': the stage has no start' end
  local title = it.ss .. ' ' .. stage.name
  -- (#45, #70) Into the ATC the right way: the GPS through a point a little before it on its own road, then to the
  -- ATC. The road map round the ATC is there only once the car is near: looked for again on the way (M.update).
  local okV, via0 = pcall(M.approachVia, stage, lat, lon, kind)
  if not (okV and via0) then okV, via0 = pcall(M.straightVia, stage, lat, lon, kind) end
  local tg = { via = okV and via0 or nil }
  -- (service parks: leaving one, out through its Service out boards first, while the car is still in the park)
  local function outOfPark()
    local st = parkSite.up() and parkSite.stops()
    local veh = getPlayerVehicle and getPlayerVehicle(0)
    if not (st and st.outAt and veh) then return nil end
    local okP, p = pcall(function() return veh:getPosition() end)
    if not (okP and p and parkSite.carInside(p.x, p.y, 10)) then return nil end
    return { lat = st.outAt.lat, lon = st.outAt.lon, name = 'Service out' }
  end
  local function setGps()
    local via = tg.via
    local pts = {}
    local out = outOfPark()
    if out then pts[#pts + 1] = out end
    if via then pts[#pts + 1] = { lat = via.lat, lon = via.lon, name = title .. ' approach' } end
    pts[#pts + 1] = { lat = lat, lon = lon, name = title .. ' ' .. kind }
    local okR = #pts > 1 and select(2, pcall(earth.gpsRoute, pts))
    if okR ~= true then pcall(earth.gpsSet, lat, lon, title .. ' ' .. kind) end
  end
  setGps()
  -- (#42: armed at the flying finish, the stage's own arrows to its stop control clear the GPS: set again once that
  -- run has let them go, M.update)
  tg.set, tg.again = setGps, not runLive()
  -- (bug sweep 17: a start control with no ATC looked for too, not only an ATC)
  if not tg.via or tg.via.straight then tg.lookVia = { stage = stage, lat = lat, lon = lon, kind = kind, tries = 0 } end
  transitGps = tg
  local ok = runner.armApproach(ev, stage, { sticky = true, title = title, rally = true,
    startOpts = { rally = true, ssLabel = it.ss, keepDamage = true, casual = R.mode == 'casual' },
    onStart = function() M.onStageLoaded() end,
    -- (#40: loaded at the ATC, behind the time control card; #58: once the car has stopped there and the player
    -- said yes to "Load the stage?")
    atBoard = true, onArrive = function() M.atControl(it, stage) end,
    onAsk = function() M.askLoad(it, stage) end })
  if not ok then return false, it.ss .. ': the stage could not be got ready' end
  log('I', logTag, 'rally: transit to ' .. title)
  return true
end

-- (the owner, rev 4: a rally with no stop at all, rally.noStops) A recovery rejoins at the next stage's start: the
-- car taken to its ATC (its start control with none), and its transit armed there once the world is in.
local function startLabel(it)
  local st = stageOf(it)
  return 'the start of ' .. tostring(it.ss) .. (st and (' ' .. st.name) or '')
end
-- skip (M.skipTransit): the card left shut -- the car is at the board and "Load the stage?" comes next, as after
-- driving in; the clock goes on to the due minute at the check-in (M.atControl, skipFor). Returns ok, why: a teleport
-- that fails on a skip is no skip (the transit armed again from where the car is).
local function goToStageStart(it, skip)
  toStop = nil
  runner.disarmApproach('the rally moved on')
  if runner.current() then pcall(runner.abort, true) end
  if not ev then load(R.eventId) end
  local stage = stageOf(it)
  local lat, lon = nil, nil
  if stage then lat, lon = runner.arrivalPoint(stage) end
  local function arm(landed)
    -- (#79) The teleport leaves the car on the raw point, turned as it was: set down on the road, facing the way on.
    -- At the ATC: SKIP_BEFORE_ATC_M before its board (inside AT_BOARD_M: at the board, as if driven in), facing it;
    -- with no ATC: behind the start line, facing along the stage. No road there yet: turned toward the start.
    if landed and stage then  -- (not after a teleport that failed: the car left where the player has it)
      local kind = select(3, runner.arrivalPoint(stage))
      local fok, placed, how
      if kind == 'ATC' then fok, placed, how = pcall(runner.faceAtc, stage, runner.SKIP_BEFORE_ATC_M, R.eventId)
      else fok, placed, how = pcall(runner.faceStage, stage, R.eventId) end
      -- (the road map is often not in yet just after a teleport: then on the matched file's ATC road point, turned
      -- along its road, as the auto recce's landing does)
      local atc = stage.controls and stage.controls.atc
      if kind == 'ATC' and not (fok and placed) and atc then
        local okR, onRoad = pcall(events.controlOnRoad, R.eventId, stage.id, 'atc', atc)
        if okR and onRoad then fok, placed, how = pcall(runner.faceAtcFrom, stage, onRoad) end
      end
      local s = stage.controls and stage.controls.start
      if not (fok and placed) and s and select(2, pcall(runner.turnToward, s.lat, s.lon)) == true then
        fok, placed, how = true, true, 'turned toward the start only'
      end
      log('I', logTag, 'rally: set down at ' .. startLabel(it) .. ': ' .. (fok and (placed and tostring(how or 'done')
        or ('left where it landed (' .. tostring(how) .. ')')) or tostring(placed))
        .. string.format(' (keep damage %s, %d set-down(s) kept)', tostring(runner.keepingDamage()), runner.keepCaught()))
    end
    local okT, whyT = armTransit()
    if not okT then say(tostring(whyT), 6, 'warning', R.name) end
    -- (a stage with no ATC to check in at -- loaded at its start, runner.arrivalPoint: the clock on now)
    if skip and okT then
      if stage and select(3, runner.arrivalPoint(stage)) == 'ATC' then skipFor = it else skipClock() end
    end
    if (not skip or not okT) and M.ui.openCard then M.ui.openCard() end
  end
  local at = { kind = 'stageStart', label = startLabel(it), name = stage and stage.name or nil }
  -- (no service to mend it: BeamNG.Earth's set-down after a teleport is a repair, and a recovery must not be one;
  -- #80: nor a skip of the transit, in any mode)
  if skip or R.mode == 'realistic' then pcall(runner.keepDamage, true) end
  if not (lat and earth.teleport(lat, lon, at.label)) then
    log('W', logTag, 'rally: could not go to ' .. at.label .. ': its transit armed from here')
    local wasSkip = skip
    skip = false             -- (not there: no skip of the clock either)
    arm()
    if wasSkip then return false, 'Could not take the car there.' end
    return true
  end
  move = { item = at, t = 0, ready = 0, thenDo = function() arm(true) end }
  if M.ui.loading then M.ui.loading('move', at, nil, skip and { noCard = true } or nil)
  elseif M.ui.closeMenu then M.ui.closeMenu() end
  return true
end

-- (the end of the rally by a recovery: what is said)
local function endedByRecovery()
  finish()
  say(rally.noStops(R) and 'That was the last stage: the rally ends unclassified.'
    or 'No service is left to rejoin at: the rally ends unclassified.', 6, 'warning', 'Rally over')
  if M.ui.openCard then M.ui.openCard() end
end

-- (#45, #70) A point before the stage's ATC (its start with none) on the road into it, so the GPS brings the car in
-- the way the stage runs: walked back APPROACH_VIA_BACK_M along the road map (props.walkRoad) from the road at the ATC,
-- turned to lead on to the start. Until 1.7.0 rev 4 it was a straight line 150 m back from the start through the ATC,
-- which ignored the roads: where the road into the ATC bends, it landed on another road and the GPS sent the car round
-- the block (the third drive, #70). A point the walk cannot keep on the same road (a sharp turn at a junction, the
-- road map's end) is no point: none is better than one on the wrong road. The way the stage runs: the ATC towards the
-- start, or with the ATC on top of the start the stage line's first stretch. { lat, lon } or nil (no road map there
-- yet: looked for again as the car comes near, M.update).
M.APPROACH_VIA_BACK_M = { 60, 45, 30 }
M.APPROACH_VIA_LOOK_M = 1500      -- (the road map round the ATC looked at from this close)
M.APPROACH_VIA_ON_ROAD_M = 4      -- (the walked point still this close to a road running the same way)
M.APPROACH_VIA_TRIES = 20         -- (looked for at most this many times on the way in: M.update)
M.APPROACH_VIA_EVERY_S = 2         -- (one look this often: the road map round the ATC comes in as the car nears it)
M.APPROACH_VIA_NEAR_M = 120        -- (... looked for down to this close: the official BeamNG.Earth's road map is only
                                   --  the roads near the car, so 300 m out could be too soon to find it. The point is
                                   --  30-60 m before the ATC: further out than this, the car is not past it yet)
M.APPROACH_STRAIGHT_M = 60         -- (no road map yet: a point this far back on the line from the start through the ATC)
M.APPROACH_STRAIGHT_DEG = 25       -- (... only where the stage's first 50 m run within this of the ATC-to-start way)

-- (notes-rally-loop 5) Before the road map round the ATC is in (on the official BeamNG.Earth only the roads near the car
-- are in it, so the road-map point was never found and the GPS went straight in, often to the far side of the board):
-- a point APPROACH_STRAIGHT_M back from the ATC on the line from the stage's start through it, which on the ATC's own
-- road is the way in. Replaced by the road-map point once that is found.
function M.straightVia(stage, lat, lon, kind)
  if kind ~= 'ATC' then return nil end
  local ctl = stage.controls or {}
  local st = ctl.start or (stage.line and stage.line[1] and { lat = stage.line[1][1], lon = stage.line[1][2] })
  if not st then return nil end
  local d = geo.metres(st.lat, st.lon, lat, lon)
  if not d or d < 20 then return nil end
  -- (only where the road runs straight on through the ATC into the stage: the stage's first 50 m heading the same way
  -- as ATC to start, within APPROACH_STRAIGHT_DEG; an ATC round a corner from the start gets no point, as before)
  local line = stage.line
  if not (line and #line >= 2) then return nil end
  local k = 2
  while k < #line and geo.metres(line[1][1], line[1][2], line[k][1], line[k][2]) < 50 do k = k + 1 end
  local c = math.cos(math.rad(lat))
  local ax, ay = (st.lon - lon) * c, st.lat - lat
  local bx, by = (line[k][2] - line[1][2]) * c, line[k][1] - line[1][1]
  local la, lb = math.sqrt(ax * ax + ay * ay), math.sqrt(bx * bx + by * by)
  if la < 1e-9 or lb < 1e-9 or (ax * bx + ay * by) / (la * lb) < math.cos(math.rad(M.APPROACH_STRAIGHT_DEG)) then
    return nil
  end
  local f = M.APPROACH_STRAIGHT_M / d
  return { lat = lat + (lat - st.lat) * f, lon = lon + (lon - st.lon) * f, backM = M.APPROACH_STRAIGHT_M, straight = true }
end
function M.approachVia(stage, lat, lon, kind)
  local ctl = stage.controls or {}
  local line = stage.line
  local fromLat, fromLon
  local st = ctl.start or (line and line[1] and { lat = line[1][1], lon = line[1][2] })
  if kind == 'ATC' and st and geo.metres(lat, lon, st.lat, st.lon) >= 20 then
    fromLat, fromLon = st.lat, st.lon
  elseif line and #line >= 2 then
    -- (the first point some 50 m into the line, carried to the control: the way the stage runs from it)
    local k = 2
    while k < #line and geo.metres(line[1][1], line[1][2], line[k][1], line[k][2]) < 50 do k = k + 1 end
    fromLat, fromLon = lat + (line[k][1] - line[1][1]), lon + (line[k][2] - line[1][2])
  end
  if not fromLat then return nil end
  local d = geo.metres(lat, lon, fromLat, fromLon)
  if not d or d < 1 then return nil end
  -- (fromLat / fromLon is the far side, past the ATC the way the stage runs: towards it is the way the car goes)
  local ax, ay = earth.toGame(lat, lon, 0)
  local tx, ty = earth.toGame(fromLat, fromLon, 0)
  if not (ax and tx) then return nil end
  local edge = props.roadAt(ax, ay, { x = tx - ax, y = ty - ay })
  if not edge then return nil end
  edge = props.orient(edge, { x = tx, y = ty })
  for _, back in ipairs(M.APPROACH_VIA_BACK_M) do
    local w = props.walkRoad(edge, -back)
    local on = w and props.roadAt(w.x, w.y, { x = w.dx, y = w.dy }, M.APPROACH_VIA_ON_ROAD_M)
    if on and math.abs(on.dx * w.dx + on.dy * w.dy) >= 0.9 then
      local vla, vlo = earth.toGeo(w.x, w.y, 0)
      if vla then return { lat = vla, lon = vlo, backM = back } end
    end
  end
  return nil
end

-- The stage loaded where the car is now (a teleport: a Casual restart, the debug panel's skip). Returns ok, why.
local function startHere(it)
  if not ev then load(R.eventId) end
  local stage = stageOf(it)
  if not stage then return false, it.ss .. ': that stage is not on this computer any more' end
  runner.disarmApproach('the rally moved on')
  toStop = nil
  card = nil
  local ok, why = runner.start(ev, stage, { rally = true, ssLabel = it.ss, keepDamage = true,
    casual = R.mode == 'casual' })
  if not ok then return false, why end
  M.onStageLoaded()
  if M.ui.loading then M.ui.loading('stage', it, stage) end
  return true
end

-- (#58) Stopped at the stage's ATC board: "Load the stage?" asked (the HUD's card, the game paused under it).
function M.askLoad(it, stage)
  if not R then return end
  question = { loadAsk = { ss = it.ss, name = stage.name,
    km = stage.lengthM and math.floor(stage.lengthM / 100 + 0.5) / 10 or nil },
    key = 'load:' .. tostring(it.ss) .. ':' .. tostring(os.clock()) }
  pcall(runner.askLayout, true)
  log('I', logTag, 'rally: stopped at the time control of ' .. tostring(it.ss) .. ', asked to load it')
end

-- The answer: 'load' (the stage loads behind the time control card) or 'notYet' (asked again once the car has left
-- the board and stopped at it again). Returns ok, why.
function M.answerLoad(what)
  if not (question and question.loadAsk) then return false, 'no stage is waiting to load' end
  question = nil
  pcall(runner.askLayout, false)
  return runner.answerLoad(what == 'load')
end

-- (#40) At the stage's ATC: the time control card up over the stage loading, its Continue once it is ready.
function M.atControl(it, stage)
  if not R then return end
  local r = runner.current()
  local tc = { ss = it.ss, name = stage.name, km = stage.lengthM and math.floor(stage.lengthM / 100 + 0.5) / 10,
    day = it.day, rally = R.name, timeIn = r and runner.formatClock(runner.clock() or 0) or nil }
  log('I', logTag, 'rally: at the time control of ' .. tostring(it.ss) .. ', the stage loads behind its card')
  -- (interface 3: a timed rally's check-in -- on time or late at once; early: wait for your minute, or check in
  -- early at a cost when the setting says so: M.continueOk)
  wait = nil
  local dueT = timed() and R.order[R.pos] == it and dueAt(R.pos) or nil
  -- (its transit skipped: the clock on to the due minute here, at the check-in -- never back)
  if skipFor == it then
    skipFor = nil
    skipClock()
  end
  if dueT then
    tc.due = wt.hm(dueT)
    if math.floor(R.clock.t / 60) < math.floor(dueT / 60) then
      wait = { item = it, dueT = dueT, tc = tc }
      tc.wait = M.waitCard(wait)
      log('I', logTag, string.format('rally: early at the time control of %s: due %s, the clock %s', tostring(it.ss),
        tc.due, wt.hm(R.clock.t)))
    else
      M.checkIn(it, tc, R.clock.t, dueT)
    end
  end
  if M.ui.atControl then M.ui.atControl(tc, stage) end
end

-- The check-in at the time control: the result on the card and in the rally (rally.checkIn). key: a stop's ('stop<i>').
function M.checkIn(it, tc, inT, dueT, key)
  local res = rally.checkIn(R, it, inT, dueT, settings.get('earlyPenalty') == true, key)
  if tc then
    tc.result, tc.wait = res, nil
    tc.timeIn = wt.hms(inT)
  end
  log('I', logTag, string.format('rally: checked in at %s %s, due %s: %s%s', tostring(it.ss or it.label), wt.hm(inT),
    wt.hm(dueT), res.kind, res.penaltyS > 0 and string.format(' (+%d s)', res.penaltyS) or ''))
  return res
end

function M.waiting() return wait end

-- The card's wait: { leftS, due }, and with the early penalty on what checking in now costs: earlyMin (whole minutes
-- early), earlyCostS -- the card then offers Continue at that cost and no skip.
function M.waitCard(w)
  local out = { leftS = math.max(0, math.ceil(w.dueT - R.clock.t)), due = w.tc and w.tc.due or wt.hm(w.dueT) }
  if settings.get('earlyPenalty') == true then
    out.earlyMin = math.max(0, math.floor(w.dueT / 60) - math.floor(R.clock.t / 60))
    out.earlyCostS = out.earlyMin * (R.earlySPerMin or rally.EARLY_S_PER_MIN)
  end
  return out
end

-- (interface 3) The wait skipped: the clock on to the due minute, checked in on time. No-op (false) with no wait, and
-- refused with the early penalty on (a free skip would be an early check-in at no cost: Continue does it, at its cost).
function M.skipWait()
  if not (wait and timed()) then return false end
  if settings.get('earlyPenalty') == true then return false end
  local w = wait
  wait = nil
  if R.clock.t < w.dueT then R.clock.t = w.dueT end
  M.checkIn(w.item, w.tc, R.clock.t, w.dueT)
  skippedAt = realT
  -- (a jump of the clock: the sky follows once the card goes and the clock runs)
  setWorld()
  return true
end

-- The game's Interact (Shift+E) is ours while waiting at the board -- a skip, or nothing with the early penalty on --
-- and for a moment after a skip: the page's own key press arrives too, and must not fall through to the start line's
-- skip of the countdown.
M.INTERACT_HOLD_S = 0.5
function M.interactHeld()
  if wait then return true end
  return skippedAt ~= nil and realT - skippedAt < M.INTERACT_HOLD_S
end

-- The time control card's Continue while you wait for your minute: with the early penalty on, the check-in now (early,
-- at its cost) and on; off, not yet (the card counts down and checks you in itself, or the wait is skipped).
function M.continueOk()
  if not wait then return true end
  if settings.get('earlyPenalty') == true then
    local w = wait
    wait = nil
    M.checkIn(w.item, w.tc, R.clock.t, w.dueT)
    return true
  end
  return false
end

-- The card gone with the wait still up (the page closed under it): the penalty on, an early check-in; off, the wait
-- skipped -- the stage is under way, so a check-in there must be.
function M.leftBoard()
  if not wait then return end
  if settings.get('earlyPenalty') == true then M.continueOk() else M.skipWait() end
end

-- (runner: the rally's stage loaded, by the transit's arrival or startHere)
function M.onStageLoaded()
  transitGps = nil
  local r = runner.current()
  if not (R and r) then return end
  card = nil
  r.rally = { mode = R.mode }
  r.rallyKey = 'rally:' .. R.mode .. ':' .. tostring(r.ssLabel)
  pcall(carShape.prepare)   -- (the parks' still copies of the car, from it as it stands at the start)
  -- (the sky at the stage's start: the rally clock as the stage loads)
  setWorld()
end

------------------------------------------------------------------------------------------ start, continue, leave

finish = function()
  local t = M.readFile(R.eventId)
  t.current, t.loop, loop = nil, nil, nil
  t.finished[#t.finished + 1] = rally.finished(R, os.date('!%Y-%m-%dT%H:%M:%SZ'))
  writeFile(R.eventId, t)
  M.block(false)
  pcall(runner.keepDamage, false)   -- (#80: a skip to the final service left it on: later teleports must repair again)
  trafficEnd()
  gpsOff()
  wait = nil
  setWorld(true)
  runner.disarmApproach('the rally is over')
  toStop, move = nil, nil
  log('I', logTag, string.format('rally: %s finished, %.1f s%s', R.name, rally.totalS(R),
    R.unclassified and ' (unclassified)' or ''))
end

-- Start a new rally (opts: mode, class, cancelled). The one saved for it before is replaced (at the start, once the
-- stages are ready). Returns ok, why.
function M.start(id, opts)
  if R and not R.done then return false, 'a rally is under way: leave it first' end
  if not load(id) then return false, 'that rally is not on this computer any more' end
  local car = M.car()
  if not car then return false, 'get in a car first' end
  -- (traffic: the start screen's pick, kept as the default next time; none sent: the default)
  local picked = opts and (opts.traffic == 'on' or opts.traffic == 'off') and opts.traffic or nil
  local r, why = rally.new(ev, { mode = opts and opts.mode, class = opts and opts.class,
    cancelled = opts and opts.cancelled, traffic = picked or M.trafficChoice(), car = car })
  if not r then return false, why end
  if picked and settings.get('rallyTraffic') ~= picked then pcall(settings.set, 'rallyTraffic', picked) end
  if question then pcall(runner.askLayout, false) end
  R, card, recoveredAt, question, move, toStop, skipFor = r, nil, nil, nil, nil, nil, nil
  savedResults = nil
  -- (the rally saved before is replaced now, as the start screen says, not only once the car is at the start)
  local t0 = M.readFile(id)
  if t0.current or t0.loop then t0.current, t0.loop = nil, nil writeFile(id, t0) end
  loop = { results = {} }
  wait = nil
  M.block(true)
  trafficStart()
  pcall(earth.forgetScene)   -- (a new rally: no player's sky kept from one a crash cut short)
  log('I', logTag, string.format('rally: %s started (%s, %s, cancelled stages %s)%s', R.name, R.mode, R.class,
    R.cancelled, R.timed and (', timed from ' .. wt.startText(R.clock.t)) or ''))
  setWorld()
  pcall(carShape.prepare)
  -- (the page stays on the time card, which follows the stages being got ready: #34)
  getReady(function() goToStop() end)
  return true
end

-- Back to the rally saved for it, at its last service (or its start). Returns ok, why.
function M.resume(id)
  if R and not R.done and R.eventId ~= id then return false, 'another rally is under way: leave it first' end
  -- (bug sweep 21) over itself while its stages are got ready: a second prep would replace this one while main.lua's
  -- auto recce runs on for the old (two at once). That one goes on; Stop ends it.
  if R and not R.done and prep then return false, 'the stages are being got ready' end
  skipFor = nil
  local t = M.readFile(id)
  if not t.current then return false, 'there is no rally saved for this one' end
  if not load(id) then return false, 'that rally is not on this computer any more' end
  local car = M.car()
  if not car then return false, 'get in a car first' end
  local want = type(t.current.car) == 'table' and t.current.car.name or nil
  if want and not M.sameCar(t.current.car, car) then
    return false, 'this rally was started in the ' .. tostring(want) .. ': get in that car to continue it'
  end
  pcall(runner.abort, true)
  runner.disarmApproach('a rally continued')
  if question then pcall(runner.askLayout, false) end
  R, card, recoveredAt, question, move, toStop = t.current, nil, nil, nil, nil, nil
  savedResults = t.current.results
  wait = nil
  M.block(true)
  pcall(carShape.prepare)
  -- (continued, even over itself still under way: the traffic as the player had it first, then the save's choice)
  trafficEnd()
  trafficStart()
  loop = { results = {} }
  if R.mode == 'realistic' and type(t.loop) == 'table' then
    local missedBefore = R.missed or 0
    rally.replayLoop(R, t.loop, board)
    -- (a timed rally: the road penalties, the clock and the last time out as the loop left them)
    if timed() then
      if type(t.loop.road) == 'table' then R.road = t.loop.road end
      if type(t.loop.clock) == 'number' then R.clock.t = t.loop.clock end
      -- (a stage left mid-run was scored as recovered by the replay: it has no time out, and the one saved is the
      -- stage before it's)
      if t.loop.lastOut ~= nil and not t.loop.started then R.lastOut = t.loop.lastOut end
    end
    log('I', logTag, string.format('rally: resumed mid-loop, %d stage(s) kept%s', #(t.loop.results or {}),
      t.loop.started and ', the stage left during scored under Super Rally' or ''))
    if rally.over(R) then
      finish()
      if M.ui.openCard then M.ui.openCard() end
      return true
    end
    if (R.missed or 0) > missedBefore then recoveredAt = R.pos end
    -- (the loop's times are in the rally now: saved as they are, so a second leave and continue does not replay
    -- them again on top of themselves)
    save()
  end
  setWorld()
  -- (the clock as the save left it: a recce in getReady can run it on, and that is no road section's time)
  local savedClock = R.clock and R.clock.t
  getReady(function()
    local it = rally.current(R)
    if it and it.kind ~= 'stage' then
      -- (a timed rally left on the road section to this stop: checked in at it at the rally clock saved, the lateness
      -- so far counted -- never early, the car would have waited short of the board)
      local key = 'stop' .. R.pos
      local dueT = timed() and not (type(R.road) == 'table' and R.road[key]) and dueAt(R.pos) or nil
      if dueT then
        M.checkIn(it, nil, math.max(savedClock or R.clock.t, math.floor(dueT / 60) * 60), dueT, key)
      end
      goToStop()
    elseif it then
      -- (left between two stages: back at the last stop's place, the transit to the stage driven from there -- a
      -- leave and continue is no skip of a road section, #33)
      local from
      for i = R.pos - 1, 1, -1 do
        local s = R.order[i]
        if s.kind ~= 'stage' then from = s.place and s.place.lat and s break end
      end
      if from and earth.teleport(from.place.lat, from.place.lon, from.place.name or from.label) then
        if M.ui.loading then M.ui.loading('resume', from) end
        move = { item = from, t = 0, ready = 0, thenDo = function()
          local okT, whyT = armTransit()
          if not okT then say(tostring(whyT), 6, 'warning', R.name) end
          if M.ui.openCard then M.ui.openCard() end
        end }
      else
        local ok, why = startHere(it)
        if not ok then say(tostring(why), 6, 'warning', R.name) end
      end
    end
  end)
  return true
end

-- Leave the rally (continue later): BeamNG's recovery back, the run stopped. The save stays at its last service.
function M.quit()
  skipFor = nil
  if not R then return true end
  -- (Realistic, timed, left on a road section: the clock as it is now kept with the loop, so a Continue checks in at
  -- the next stop with the lateness so far)
  if loop and not R.done and timed() and not runLiveAny() then pcall(saveLoop) end
  -- (the sky given back first: nothing after may leave it on the rally's date)
  pcall(setWorld, true)
  if M.inRun() then pcall(runner.abort, true) end
  runner.disarmApproach('the rally was left')
  pcall(runner.keepDamage, false)   -- (#80: a skip's kept damage ends with the rally: later teleports repair again)
  if toStop or (R and not R.done) then gpsOff() end
  -- (the service's board and tent: taken away now, unless the rally ended there and the car stands by it)
  local s = props.site('service')
  if s and s.rally and not s.left then props.dropSite('service') end
  if R and R.done then parkSite.leave() else parkSite.clear() end
  R, card, recoveredAt, loop, move, toStop, prep, wait = nil, nil, nil, nil, nil, nil, nil, nil
  if question then question = nil pcall(runner.askLayout, false) end
  M.block(false)
  trafficEnd()
  return true
end

-- (#71) The finished card's two buttons, both done with the rally (it is kept as finished already): the run and the
-- stage layout put away, BeamNG's own recovery back. main.lua then opens Home (New rally) or closes the menu
-- (Continue driving). Returns ok, why.
function M.endRally()
  if not R then return true end
  if not rally.over(R) then return false, 'the rally is not over: Save and quit, or Retire' end
  pcall(runner.abort, true)
  return M.quit()
end

-- Retire: the saved rally thrown away (its finished ones kept).
function M.abandon(id)
  if R and R.eventId == id then M.quit() end
  local t = M.readFile(id)
  if t.current or t.loop then
    t.current, t.loop = nil, nil
    writeFile(id, t)
  end
  return true
end

-- What leaving now costs, for its confirm: { at = where you continue from, superRally = the stage scored under Super
-- Rally (Realistic, mid-stage), redo = [stages driven again] (Casual: the times since the save are not kept) }.
function M.leaveInfo()
  if not R then return nil end
  local out = { at = R.savedLabel == 'Start' and 'the start' or R.savedLabel or 'the start' }
  if R.mode == 'realistic' then
    local r = runner.current()
    if runLive() and r.state == 'running' then out.superRally = r.ssLabel end
  else
    local redo = {}
    for _, d in ipairs(rally.doneStages(R)) do
      if not (savedResults and savedResults[d.item.ss]) then redo[#redo + 1] = d.item.ss end
    end
    out.redo = redo
  end
  return out
end

------------------------------------------------------------------------------------------ the way through it

-- The time card's main button. At a stop: out of it, to the next stage. Otherwise: back to driving (the transit
-- armed again if it was lost). Returns ok, why.
function M.goNext()
  if not R then return false, 'no rally under way' end
  if rally.over(R) then return false, 'the rally is over' end
  if prep then return false, 'the stages are being got ready' end
  if move then return false, 'on the way to ' .. tostring(move.item.label) end
  if runLive() then return true end              -- (a stage under way: just back to it)
  local it = rally.current(R)
  if it.kind ~= 'stage' then
    if not rally.isServiced(R) then
      -- (not there yet: a service is driven to, an overnight or a stop with no place is gone to)
      if (it.kind == 'service' or it.kind == 'overnight') and it.place and not recoveredAt then
        if not toStop then driveToStop()
        elseif (toStop.distM or math.huge) <= M.ARRIVE_NEAR_M and M.stoppedNow() then arrive(true, toStop.inT) end
        return true
      end
      goToStop()
      return true
    end
    local wasPlaced = it.place and it.place.lat
    leaveStopSite()
    rally.serviceOut(R)
    setWorld()                 -- (a timed rally: out at the stop's scheduled time)
    recoveredAt = nil
    it = rally.current(R)
    if not it then return false, 'the rally is over' end
    -- (a stop with no place on the map was done where the car stood, which may be anywhere: taken to the stage)
    if not wasPlaced and it.kind == 'stage' then return startHere(it) end
  end
  return armTransit()
end

-- The runner's finish (runner.onFinished, a pass of the rally): its time kept, the results card's data made, and the
-- way on armed: the next stage's transit, or the service's.
function M.onFinished(res)
  if not R then return end
  -- (a timed rally: the stage's time out, where the road section on from it starts)
  if timed() then
    local cur = rally.current(R)
    res.outT = cur and cur.kind == 'stage' and rally.timeOut(cur, res.startT, res.finishT) or nil
  end
  local it, why = rally.stageDone(R, res)
  if not it then log('W', logTag, 'rally: ' .. tostring(why)) return end
  if loop and not rally.over(R) then
    loop.results[#loop.results + 1] = { timeS = res.timeS, stageS = res.stageS, penaltyS = res.penaltyS,
      outT = res.outT }
    loop.started = false
    saveLoop()
  end
  local st = rally.stageStanding(board, it, res.timeS, R.class)
  local ov = rally.standing(R, board)
  local stage = stageOf(it)
  local nx = rally.current(R)
  card = { ss = it.ss, name = stage and stage.name or it.stageId, timeS = res.timeS, stage = st, overall = ov,
    mode = R.mode, canRestart = R.mode == 'casual' and not rally.over(R), last = rally.over(R),
    next = nx and (nx.kind == 'stage' and (nx.ss .. ' ' .. stageName(nx)) or nx.label) or nil,
    driven = nx and (nx.kind == 'stage' or ((nx.kind == 'service' or nx.kind == 'overnight') and nx.place ~= nil)) or nil }
  local r = runner.current()
  if r then
    r.rally = { mode = R.mode, card = card }
    r.rallyKey = 'card:' .. it.ss .. ':' .. tostring(res.timeS)
  end
  if rally.over(R) then finish() return end
  if nx.kind == 'stage' then armTransit()
  elseif (nx.kind == 'service' or nx.kind == 'overnight') and nx.place then driveToStop() end
end
runner.onFinished = function(res) M.onFinished(res) end

-- The car stopped (under the stop speed, BeamNG.Earth's pose).
function M.stoppedNow()
  local p = earth.pose()
  return p ~= nil and (p.speed or 0) < runner.STOPPED_MS
end

-- The stop the rally rejoins at after a recovery from item i on: the next stop's label (nil: none). The final service
-- is no stop to rejoin at (rally.recover ends the rally unclassified there), so reaching it is nil too.
local function nextStopLabel(from)
  for i = from, #R.order do
    local it = R.order[i]
    if it.kind ~= 'stage' then
      if it.final then return nil end
      return it.label
    end
  end
  return nil
end
M._nextStopLabel = function(from) return R and nextStopLabel(from) or nil end

-- A question up (#59: the recovery key does nothing then; A on its card answers it).
function M.asking()
  if question then return true end
  local r = R and runner.current()
  return r ~= nil and r.inRally == true and r.rally ~= nil and r.rally.ask ~= nil
end

-- (bug sweep A3, the owner: as the game's rally mode, gameplay/rally/recoveryClockAdvance.lua) On a road section a
-- recovery costs TRANSIT_RECOVER_S and a flip upright TRANSIT_FLIP_S, kept with the road penalties (R.road, keys
-- 'rec<n>': in the rally total, rally.roadPenaltyS). The setting resetPenalty off: free, as on a stage.
M.TRANSIT_RECOVER_S = 60
M.TRANSIT_FLIP_S = 10
-- (on a road section now: to the next stage with none of its run loaded, or to a stop not yet reached)
local function onRoadSection()
  if not R or R.done or move or prep or runLive() then return false end
  local cur = rally.current(R)
  return cur ~= nil and (cur.kind == 'stage' or (toStop ~= nil and not rally.isServiced(R)))
end
local function roadCharge(sec, what)
  -- (a timed rally only: an untimed one shows no road time, so a charge there would be a total with nothing to say why)
  if not (R and sec > 0 and timed()) or settings.get('resetPenalty') == false then return end
  R.road = type(R.road) == 'table' and R.road or {}
  local n = 1
  while R.road['rec' .. n] do n = n + 1 end
  R.road['rec' .. n] = { kind = what, penaltyS = sec }
  log('I', logTag, string.format('rally: %s on the road section: +%d s', what, sec))
  say('On the road section.', 3, 'warning', string.format('%s: +%d s', what == 'flip' and 'Flip upright' or 'Recovery', sec))
  pcall(saveLoop)
end
-- (main.flipUpright, the car turned back onto its wheels)
function M.onFlip()
  if onRoadSection() then roadCharge(M.TRANSIT_FLIP_S, 'flip') end
end

-- The rally's recovery key (main.backOnRoad). On a transit (no stage loaded, the game's own recovery blocked): in
-- Casual the car put back on the nearest road (+TRANSIT_RECOVER_S, the car mended); in Realistic (#69) the Recover?
-- question, as on a stage. During a stage of the rally: below. Returns true when it was the rally's.
function M.recoverKey()
  if not R or R.done then return false end
  -- (#59: a question up is answered on its card, A / B; the key, which is also the pad's "right", does nothing)
  if M.asking() then return true end
  if not M.inRun() or not runLive() then
    if move or prep then return true end
    -- (a stage that failed to start: put away, its transit armed again, the car put back on the road -- free: the
    -- failure was ours, not the driver's, so no Recover? question for it)
    if M.inRun() and runner.current().state == 'failed' then
      pcall(runner.abort, true)
      local it = rally.current(R)
      if it and it.kind == 'stage' then armTransit() end
      if not runner.recoverToRoad() then say('No road found near the car.', 3, 'warning', 'Recovery')
      elseif R.mode == 'casual' then M.repair() end
      return true
    end
    -- (#69) Realistic: no free recovery on a transit. Recover = back in at the next service under Super Rally, the
    -- stages before it missed (on the way to a stop, taken to it). Waiting at a stop is no transit: free there.
    local cur = rally.current(R)
    local onTransit = cur and (cur.kind == 'stage' or (toStop ~= nil and not rally.isServiced(R)))
    if R.mode == 'realistic' and onTransit then
      local nx = cur.kind == 'stage' and stageOf(cur)
      -- (toStop: on the way to a stop with no stage before it, recovering is a teleport to that stop and no stage is
      -- missed -- the card says so plainly; whether it should cost anything is the owner's call, not made here)
      -- (no stop in the rally: to the start of the stage it is on its way to, nothing missed either)
      local free = cur.kind ~= 'stage' or rally.noStops(R)
      local stop = (cur.kind ~= 'stage' and cur.label) or (free and startLabel(cur)) or nextStopLabel(R.pos)
      question = { ask = { transit = true, ss = cur.kind == 'stage' and cur.ss or nil, name = nx and nx.name or nil,
        stop = stop, toStop = free or nil },
        key = 'ask:transit:' .. tostring(os.clock()) }
      pcall(runner.askLayout, true)
      log('I', logTag, 'rally: Recover? asked on the transit to ' .. tostring(itemLabel(cur)))
      return true
    end
    local ok = runner.recoverToRoad()
    if not ok then say('No road found near the car.', 3, 'warning', 'Recovery')
    else
      if R.mode == 'casual' then M.repair() end        -- (Casual: a car broken on a road section is fixed too)
      if onTransit then roadCharge(M.TRANSIT_RECOVER_S, 'recovery') end
    end
    return true
  end
  local r = runner.current()
  -- (Casual, and Realistic between the check-in and the start -- toAtc, toStart, waitStart: not timed yet, so free)
  if R.mode == 'casual' or r.state ~= 'running' then
    -- (Casual on the timed stage: +5 s, runner.BACK_ON_ROAD_PENALTY_S; else free. Casual: the car mended too)
    runner.backOnRoad({ repair = R.mode == 'casual' })
    return true
  end
  -- Realistic, on the stage: the question (#59: the game paused under it, answered on its card: no time-out, and the
  -- key again is no answer)
  r.rally = r.rally or { mode = R.mode }
  -- (no stop in the rally: the next stage's start; on the last stage, the end -- ask.last)
  local stop, last = nil, nil
  if rally.noStops(R) then
    local nx = R.order[R.pos + 1]
    if nx and nx.kind == 'stage' then stop = startLabel(nx) else last = true end
  else
    stop = nextStopLabel(R.pos + 1)
  end
  r.rally.ask = { ss = r.ssLabel, name = r.stage and r.stage.name, stop = stop, last = last }
  r.rallyKey = 'ask:' .. tostring(r.ssLabel) .. ':' .. tostring(os.clock())
  return true
end

-- (the HUD's stream: runner.askSource / askKey) A question with no stage under way, as ours.rally carries it, or nil.
function M.askInfo()
  if not (R and question) then return nil end
  question.mode = R.mode
  return question
end
runner.askSource = function() return M.askInfo() end
runner.askKey = function() return question and question.key or nil end

-- (main.onUpdate) a teleport to a stop settling, a service driven to, a stage started (Realistic: from then on
-- leaving scores it under Super Rally).
function M.update(dt, dtSim)
  lateDeleteTick(dt)
  pcall(parkSite.update, dt)
  pcall(carShape.update)
  dt = dt or 0
  realT = realT + dt
  frameN = frameN + 1
  -- (traffic Off: held at 0 against BeamNG.Earth and the player putting it back, as the runner holds it for a stage)
  if traffic and traffic.mode == 'off' then
    traffic.t = traffic.t + dt
    if traffic.t >= M.TRAFFIC_HOLD_S then traffic.t = 0 pcall(trafficHold) end
  end
  if timed() and not R.done then
    if wait then
      -- (waiting for your minute at the board: the clock runs on real time under the card, and checks you in on it)
      R.clock.t = R.clock.t + dt
      wait.tc.wait = M.waitCard(wait)
      if R.clock.t >= wait.dueT then
        local w = wait
        wait = nil
        M.checkIn(w.item, w.tc, w.dueT, w.dueT)
      end
    else
      local paused = clockPausedNow()
      if not paused then R.clock.t = R.clock.t + (dtSim or dt) end
      -- (BeamNG.Earth's sky runs on wall-clock time from where it was set and knows nothing of pauses: set again as a
      -- loading screen or a menu goes -- a jump made under it as a jump, else as a catch-up)
      -- (a jump is set as soon as the clock runs, paused before or not: a skip at the board can come unpaused)
      -- (and the setting turned off or on in the menu: given back, or set, as it closes)
      if not paused and worldDue then setWorld()
      elseif wasPaused and not paused and (world or (realWorldOn() and timed())) then setWorld(false, true) end
      -- (and whenever the two have drifted apart all the same while the clock runs: a game pause of its own, slow
      -- motion. Never while it is paused: the sky would be set to a clock standing still)
      if not paused and world and world.t and math.abs((world.t + (realT - world.real)) - R.clock.t) > M.WORLD_DRIFT_S then
        setWorld(false, true)
      end
      wasPaused = paused
    end
  end
  -- ("Load the stage?" whose approach went -- the rally moved on, a run started: nothing left to answer)
  if question and question.loadAsk then
    local a = runner.approaching()
    if not (a and a.asked) then question = nil pcall(runner.askLayout, false) end
  end
  if not R then return end
  if loop and not loop.started and R.mode == 'realistic' then
    local r = runner.current()
    if r and r.inRally and r.state == 'running' then loop.started = true saveLoop() end
  end
  -- (#42) the transit's GPS set again once the finished stage's run let its arrows go, and whenever it has none
  if transitGps and not move and not toStop then
    local rr = runner.current()
    local cur = rally.current(R)
    if not (cur and cur.kind == 'stage') or not runner.approaching() then transitGps = nil
    elseif not runLive() and not (rr and rr.routeTarget) then
      transitGps.t = (transitGps.t or 0) - dt
      if transitGps.t <= 0 then
        transitGps.t = M.ARRIVE_POLL_S
        -- (not near the ATC: arrived there, BeamNG.Earth's GPS clears itself, and must not be sent round again)
        local ap = runner.approachInfo()
        local far = not (ap and ap.distM) or ap.distM > 300
        -- (#70: the road map round the ATC in now: its direction point on the road, and the GPS set through it)
        local lv = transitGps.lookVia
        local due = lv and (lv.nextT or 0) <= (transitGps.clock or 0)
        transitGps.clock = (transitGps.clock or 0) + M.ARRIVE_POLL_S
        local near = ap and ap.distM and ap.distM <= M.APPROACH_VIA_NEAR_M
        if lv and due and not near and ap and ap.distM and ap.distM <= M.APPROACH_VIA_LOOK_M then
          -- (a look every APPROACH_VIA_EVERY_S once inside the radius, at most APPROACH_VIA_TRIES: the road map round
          -- the ATC comes in as the car nears it, and the walk along it is not free)
          lv.tries = (lv.tries or 0) + 1
          lv.nextT = transitGps.clock + M.APPROACH_VIA_EVERY_S
          local okV, via = pcall(M.approachVia, lv.stage, lv.lat, lv.lon, lv.kind)
          if okV and via then
            transitGps.lookVia, transitGps.via = nil, via
            transitGps.set()
            log('I', logTag, string.format('rally: the GPS set through %s\'s approach, %d m before its time control',
              tostring(cur.ss), via.backM or 0))
          elseif lv.tries >= M.APPROACH_VIA_TRIES then
            transitGps.lookVia = nil
            log('I', logTag, 'rally: no road-map approach point for ' .. tostring(cur.ss) .. (transitGps.via
              and ': the GPS kept through the point on the line before its time control' or ': the GPS goes straight in'))
          end
        elseif lv and near then
          transitGps.lookVia = nil
        end
        if far and (not transitGps.again or earth.gps() == nil) then
          transitGps.again = true
          transitGps.set()
          log('I', logTag, 'rally: the GPS set to ' .. tostring(cur.ss) .. ' again')
        end
      end
    end
  end
  if move then
    move.t = move.t + dt
    move.ready = earth.ready() and move.t > 2 and (move.ready + dt) or 0
    -- (a stop with a park: the park worked out behind the loading screen first, so the car is set down in its bay)
    local parkWait = false
    if move.ready >= runner.TELEPORT_SETTLE_S and move.item and move.item.kind ~= 'stage' and parkSite.working()
      and parkSite.key() == parkKey() and (move.parkT or 0) < M.PARK_WAIT_S
      and not (parkSite.phase() == 'wait' and (move.parkT or 0) > 3) then
      -- (still 'wait' after a few seconds: the car was set down too far from the point for it to start)
      move.parkT = (move.parkT or 0) + dt
      parkWait = true
    end
    if not parkWait and (move.ready >= runner.TELEPORT_SETTLE_S or move.t > M.MOVE_WAIT_S) then
      if move.t > M.MOVE_WAIT_S then log('W', logTag, 'rally: the world took long to load at the stop') end
      local thenDo = move.thenDo
      if thenDo then move = nil thenDo() else arrive() end
    end
  elseif toStop then
    toStop.t = toStop.t - dt
    if toStop.t <= 0 then
      toStop.t = M.ARRIVE_POLL_S
      -- (#42) The stage's own arrows (to its stop control) clear BeamNG.Earth's GPS and wipe the road arrows as the run
      -- ends, so the service's GPS set at the finish was gone: set again once the stage's run has let the arrows go,
      -- and whenever the GPS has no destination after that.
      local rr0 = runner.current()
      if not runLive() and not (rr0 and rr0.routeTarget) then
        local g = earth.gps()
        if not toStop.gpsAgain or g == nil then
          toStop.gpsAgain = true
          stopGps(toStop)
          log('I', logTag, 'rally: the GPS set to ' .. tostring(toStop.item.label) .. ' again')
        end
      end
      -- (service parks: its park down now -- the single board and tent taken away, the GPS set through its Service in
      -- boards to the bay)
      local pk = parkUp()
      if pk and not toStop.park then
        toStop.park = true
        local s = props.site('service')
        if s and s.rally then props.dropSite('service') end
        if not runLive() then stopGps(toStop) end
      end
      local p = earth.pose()
      if p and p.lat then
        toStop.distM = geo.metres(p.lat, p.lon, toStop.lat, toStop.lon)
        -- (#67, #68: stopped at its board once that is down, else stopped near its point; never at speed)
        toStop.boardM = boardM(p)
        local stopped = (p.speed or 0) < runner.STOPPED_MS
        local there
        toStop.bayM = nil
        -- (this stop's park still being worked out, the car near enough for it to have started)
        toStop.holdPark = parkSite.working() and parkSite.key() == parkKey() and parkSite.phase() ~= 'wait' or nil
        if pk then
          -- (in by its Service in boards: the time taken there; there once stopped in the bay)
          local gx, gy = earth.toGame(p.lat, p.lon, 0)
          local dIn = gx and parkSite.toIn(gx, gy)
          if dIn and dIn <= M.PARK_IN_M and not toStop.inT and timed() then
            toStop.inT = R.clock.t
            log('I', logTag, 'rally: in at the service park\'s boards')
          end
          local inBay = false
          if gx then
            local dB, ib = parkSite.inBay(gx, gy, M.BAY_GROW_M)
            toStop.bayM, inBay = dB, ib == true
          end
          there = inBay
        elseif toStop.park then
          -- (its park being put down again -- a world shift: not there until it is back)
          there = false
        elseif toStop.holdPark then
          -- (still being worked out with the car stopped at the board: a few seconds' grace for the park, then done
          -- there the old way -- arriving drops the unfinished park)
          local atBoard = (toStop.boardM and toStop.boardM <= M.BOARD_ARRIVE_M) or (toStop.distM <= M.ARRIVE_NEAR_M)
          if atBoard and stopped then toStop.holdT = (toStop.holdT or 0) + M.ARRIVE_POLL_S else toStop.holdT = 0 end
          there = toStop.holdT >= M.PARK_HOLD_S
        elseif toStop.boardM then there = toStop.boardM <= M.BOARD_ARRIVE_M
        else there = toStop.distM <= M.ARRIVE_NEAR_M end
        local rr = runner.current()
        local cardUp = rr and rr.resultsOpen       -- (the stage's card read first: arriving takes the run away)
        if not runLive() and not cardUp and stopped and there then
          arrive(true, toStop.inT)
        end
      end
    end
  end
end

M.WORLD_DRIFT_S = 60

-- The service being driven to, for the HUD's line and the game's Messages app: { name, distM, rally } or nil.
local tInfo
function M.transitInfo()
  -- (#35) Waiting at a stop (the start, a service, after its card was closed): never nothing on screen. The line says
  -- the rally is ready and how to go on.
  if R and not toStop and not move and not prep and not R.done and not rally.over(R) and not runLive() then
    local it = rally.current(R)
    if it and it.kind ~= 'stage' then
      local nx = rally.nextStage(R)
      local name
      if rally.isServiced(R) then
        name = (it.kind == 'start' and 'Rally ready' or (it.label .. ' done')) ..
          (nx and (' · ' .. nx.ss .. ' ' .. stageName(nx) .. ' next') or '')
      else
        name = 'Next: ' .. tostring(it.label) .. (it.name and (' · ' .. it.name) or '')
      end
      if not (tInfo and tInfo.waiting and tInfo.name == name) then
        tInfo = { name = name, rally = true, waiting = true }
      end
      return tInfo
    end
  end
  if not (R and toStop) then tInfo = nil return nil end
  -- (service parks: the distance to your bay once the park is down, and the line says to stop in it)
  local dm = toStop.bayM or toStop.distM
  local d = dm and math.floor(dm / 10 + 0.5) * 10 or nil
  -- (#67: near the stop, the line says to stop at its board -- or near its point while its board is not down)
  local near = toStop.bayM or toStop.boardM or toStop.distM
  local stop = near and near <= runner.STOP_HINT_M and
    (toStop.bayM and 'Stop in your bay to check in' or toStop.boardM and 'Stop at the board to check in'
      or 'Stop here to check in') or nil
  if not (tInfo and tInfo.item == toStop.item and tInfo.distM == d and tInfo.stop == stop) then
    tInfo = { item = toStop.item, name = toStop.item.label .. (toStop.item.name and (' · ' .. toStop.item.name) or ''),
      distM = d, rally = true, stop = stop }
  end
  return tInfo
end

-- The Recover? question answered: 'recover' (the stage ends, Super Rally, the car to the next stop) or 'keep'.
function M.answer(what)
  -- (#69: the transit's question)
  if R and question and question.ask then
    question = nil
    pcall(runner.askLayout, false)
    if what ~= 'recover' then return true end
    local cur = rally.current(R)
    -- (no stop in the rally: taken to the start of the stage it was on its way to, nothing missed)
    if cur and cur.kind == 'stage' and rally.noStops(R) then
      card = nil
      log('I', logTag, 'rally: recovered on the transit, to ' .. startLabel(cur))
      goToStageStart(cur)
      return true
    end
    if cur and cur.kind == 'stage' then
      local out, why = rally.recover(R, board)
      if not out then return false, why end
      runner.disarmApproach('recovered on the transit')
      card = nil
      if rally.over(R) then
        endedByRecovery()
        return true
      end
      recoveredAt = R.pos
    end
    log('I', logTag, 'rally: recovered on the transit, on to ' .. tostring(itemLabel(rally.current(R))))
    goToStop()
    return true
  end
  if not (R and M.inRun()) then return false, 'no rally stage under way' end
  local r = runner.current()
  if what ~= 'recover' then
    if r.rally then r.rally.ask = nil end
    r.rallyKey = 'kept:' .. tostring(os.clock())
    return true
  end
  if not (r.state == 'running' and r.rally and (r.rally.ask or r.rally.forced)) then
    return false, 'the stage is not under way'
  end
  local out, why = rally.recover(R, board)
  if not out then return false, why end
  pcall(runner.abort, true)
  card = nil
  if rally.over(R) then
    endedByRecovery()
  else
    recoveredAt = R.pos
    if out.stage then
      -- (a rally with no service is never saved again after its start: the loop is all a Continue has, so it must
      -- hold this recovery too, or the next stage's time would be replayed onto the stage given up)
      if loop then
        loop.results[#loop.results + 1] = { recovered = true }
        loop.started = false
        saveLoop()
      end
      goToStageStart(out.stage)
    else goToStop() end
  end
  return true
end

-- A reset that got past the block (the game's radial menu, a script): Realistic counts it as giving the stage up.
function M.onRallyReset()
  if not (R and M.inRun()) then return end
  if R.mode == 'realistic' and runner.current().state == 'running' then
    say('A reset during a Realistic rally ends the stage.', 6, 'warning', 'Super Rally')
    local r = runner.current()
    r.rally = r.rally or { mode = R.mode }
    r.rally.forced = true
    M.answer('recover')
  end
end
runner.onRallyReset = function() M.onRallyReset() end
runner.transitSource = function() return M.transitInfo() end
runner.rallyOn = function() return R ~= nil and not R.done end
events.keepShown = function(id) return R ~= nil and not R.done and R.eventId == id end

-- The results card's buttons in a rally: 'continue' (the time card; an overnight is gone to), 'restart' (Casual: the
-- stage again, from its start), 'close' (back to driving: the transit is armed already).
function M.resultsAction(what)
  if not R then return false, 'no rally' end
  if what == 'restart' then
    local it, why = rally.restart(R)
    if not it then return false, why end
    card = nil
    toStop = nil
    gpsOff()
    return startHere(it)
  elseif what == 'continue' or what == 'menu' then
    pcall(runner.closeResults)
    local it = rally.current(R)
    -- (#48: an overnight is driven to now, at the service park, as a service is; one with no place is gone to)
    if it and it.kind == 'overnight' and not it.place and not rally.isServiced(R) then goToStop() return true end
    if M.ui.openCard then M.ui.openCard() end
    return true
  end
  pcall(runner.closeResults)
  return true
end

-- (+skiptransit) The player's skip of a road section, the time card's "Skip transit": on the way to a stage's time control,
-- or to a service or overnight not yet reached. The car is taken there and, on a timed rally, the clock goes on to
-- the due minute -- checked in on time, never earlier than that and never back (already late stays late). At a stop,
-- checked in at its "in" control as if driven in; at a stage's time control, "Load the stage?" as if driven in.
-- Not offered once the car is near (runner.STOP_HINT_M, where the line says to stop at the board): driven in from there.
function M.canSkip()
  if not R or R.done or rally.over(R) or prep or move or wait or question or runLive() then return false end
  local it = rally.current(R)
  if not it then return false end
  local near = runner.STOP_HINT_M
  if it.kind == 'stage' then
    if not runner.approaching() then return false end
    local ap = runner.approachInfo()
    return not (ap and type(ap.distM) == 'number' and ap.distM <= near)
  end
  return toStop ~= nil and toStop.item == it and not rally.isServiced(R)
    and not (type(toStop.distM) == 'number' and toStop.distM <= near)
end

skipClock = function()
  if not (R and timed()) then return end
  local dueT = dueAt(R.pos)
  if dueT and R.clock.t < dueT then
    log('I', logTag, string.format('rally: transit skipped, the clock %s -> %s', wt.hm(R.clock.t), wt.hm(dueT)))
    R.clock.t = dueT
    setWorld()
  end
end

function M.skipTransit()
  if not M.canSkip() then return false, 'no transit to skip' end
  local it = rally.current(R)
  log('I', logTag, 'rally: transit to ' .. tostring(itemLabel(it)) .. ' skipped')
  if it.kind == 'stage' then return goToStageStart(it, true) end
  return goToStop(true)
end

------------------------------------------------------------------------------------------ the developer panel (#29)

-- Skip the transit: the car taken to where it was driving (the next stage's start, or the service).
function M.debugSkipTransit()
  if not R then return false, 'no rally' end
  if prep or move then return false, 'busy' end
  local it = rally.current(R)
  if not it then return false, 'the rally is over' end
  if it.kind == 'stage' then
    if runLive() then return false, 'the stage is loaded already' end
    return startHere(it)
  end
  if rally.isServiced(R) then return false, 'at the stop already: Service out first' end
  return goToStop()
end

-- What the developer panel shows of the rally: a line, or nil.
function M.debugLine()
  if not R then return nil end
  local it = rally.current(R)
  return string.format('%s · %s · at %s%s%s%s%s', R.name, R.mode, tostring(itemLabel(it) or 'the end'),
    timed() and (' · ' .. wt.dateText(R.clock.t) .. ' ' .. wt.hm(R.clock.t)) or '',
    prep and ' · getting ready' or '', move and ' · moving to the stop' or '',
    toStop and string.format(' · driving to %s (%.0f m)', toStop.item.label, toStop.distM or -1) or '')
end

------------------------------------------------------------------------------------------ the time card's data

-- Everything the time card shows: the running order with your times and places, where you are and what is next,
-- the Super Rally card, the overall standing, what leaving costs. nil with no rally.
function M.uiCard()
  if not R then return nil end
  if not ev then load(R.eventId) end
  local rows = {}
  local cur = rally.current(R)
  -- (#57: the start is on the first stage's day, so its day's header goes above it)
  local firstDay = nil
  for _, it in ipairs(R.order) do if it.kind == 'stage' then firstDay = it.day break end end
  for i, it in ipairs(R.order) do
    local row = { kind = it.kind, label = it.kind == 'stage' and it.ss or it.label, name = it.kind == 'stage'
      and stageName(it) or it.name, km = it.km, day = it.day or (it.kind == 'start' and firstDay or nil),
      next = i == R.pos or nil, done = i < R.pos or nil, final = it.final or nil }
    if timed() then
      -- (interface 2: a timed rally's controls; additions B: a stop's at its "in" control, as a stage's)
      local key = it.kind == 'stage' and it.ss or ('stop' .. i)
      local road = it.kind ~= 'start' and type(R.road) == 'table' and R.road[key] or nil
      if road then
        -- (roadKind: as checked in -- the card cannot tell late from early by 'HH:MM' over midnight)
        row.due, row.timeIn, row.roadPenaltyS = wt.hm(road.dueT), wt.hm(road.inT), road.penaltyS
        row.roadKind = road.kind
      elseif it.kind ~= 'start' then
        row.due = wt.hm(dueAt(i))
      end
      if it.kind ~= 'stage' and it.kind ~= 'start' then row.inType = it.inType end
      -- (a row ahead whose due isn't known yet: its road section's target instead of "–". Not a stop already done
      -- with no check-in -- a teleport there leaves its row blank)
      if not road and not row.due and i >= R.pos and it.kind ~= 'start'
        and not (i == R.pos and it.kind ~= 'stage' and rally.isServiced(R)) then
        local prev = R.order[i - 1]
        if it.kind == 'stage' then
          row.targetMin = (prev and prev.kind ~= 'stage') and it.outTargetMin or it.targetMin
        else
          row.targetMin = it.inTargetMin
        end
      end
      if it.kind ~= 'stage' and it.outT and not it.final then row.outAt = wt.hm(it.outT) end
    end
    if it.kind == 'stage' then
      local res = R.results[it.ss]
      if res then
        row.timeS, row.superRally = res.timeS, res.superRally or nil
        local stp = rally.stageStanding(board, it, res.timeS, R.class)
        if stp then row.pos, row.of = stp.pos, stp.of end
      end
      row.cancelledReal = it.cancelledReal
      -- (plan E: the stage's stored weather in a word, for the time card)
      row.weather = M.weatherWord(weatherOf(it))
    end
    rows[#rows + 1] = row
  end
  local nx, nxi = rally.nextStage(R)
  local nextStage = nil
  if nx then
    local s = stageOf(nx)
    nextStage = { ss = nx.ss, name = s and s.name or nx.stageId, km = nx.km, lengthM = s and s.lengthM }
  end
  local sr = nil
  if recoveredAt and recoveredAt == R.pos and R.superRally then
    sr = {}
    local add = 0
    for _, m in ipairs(R.superRally) do
      sr[#sr + 1] = { ss = m.item.ss, name = stageName(m.item), classBestS = m.result.classBestS,
        addS = m.result.addS, timeS = m.result.timeS, from = m.result.from }
      add = add + (m.result.addS or 0)
    end
    sr = { rows = sr, addS = add, at = cur and cur.label }
  end
  local held = {}
  for _, h in ipairs(R.heldOut or {}) do held[#held + 1] = { ss = h.ss, why = h.why } end
  -- where the car is in the rally now: 'prep', 'moving', 'stop' (at a service, done), 'toStop' (driving to it),
  -- 'transit' (driving to the next stage), 'stage' (a stage loaded), 'done'
  local phase
  if rally.over(R) then phase = 'done'
  elseif prep then phase = 'prep'
  elseif move then phase = 'moving'
  elseif runLive() then phase = 'stage'
  elseif cur and cur.kind ~= 'stage' then phase = rally.isServiced(R) and 'stop' or (toStop and 'toStop' or 'toGo')
  else phase = 'transit' end
  local ap = runner.approachInfo()
  local transit = nil
  if phase == 'transit' and ap then transit = { name = ap.name, distM = ap.distM }
  elseif phase == 'toStop' and toStop then transit = { name = cur.label .. (cur.name and (' · ' .. cur.name) or ''),
    distM = toStop.distM } end
  local td = transit and (phase == 'transit' or phase == 'toStop') and M.transitDue() or nil
  if td then transit.due, transit.leftS, transit.late, transit.penaltyS = td.due, td.leftS, td.late, td.penaltyS end
  -- (plan E: the next stage's stored weather)
  if transit then transit.weather = M.weatherWord(weatherOf(weatherItem(R))) end
  -- (additions B) at a stop checked in: its check-in for the stop card
  local checkIn = nil
  local ciRoad = timed() and cur and cur.kind ~= 'stage' and type(R.road) == 'table' and R.road['stop' .. R.pos] or nil
  if ciRoad then
    local inType = ciRoad.inType or cur.inType
    checkIn = { inType = inType, due = wt.hm(ciRoad.dueT),
      timeIn = wt.hms(ciRoad.inT),
      kind = ciRoad.kind, min = ciRoad.min, penaltyS = ciRoad.penaltyS, free = ciRoad.free,
      outAt = (cur.outT and not cur.final) and wt.hm(cur.outT) or nil }
  end
  return {
    id = R.eventId, name = R.name, mode = R.mode, class = R.class, car = R.car and R.car.name,
    cancelled = R.cancelled, rows = rows, pos = R.pos, phase = phase, transit = transit,
    at = cur and { kind = cur.kind, label = cur.kind == 'stage' and cur.ss or cur.label,
      name = cur.kind == 'stage' and stageName(cur) or cur.name, serviced = rally.isServiced(R) or nil,
      checkIn = checkIn } or nil,
    prep = prep and M.prepInfo() or nil,
    nextStage = nextStage, nextIndex = nxi, superRally = sr, overall = rally.standing(R, board),
    totalS = rally.totalS(R), done = rally.over(R) or nil, unclassified = R.unclassified or nil,
    heldOut = #held > 0 and held or nil, leave = M.leaveInfo(), hasBoard = board ~= nil or nil,
    -- (interface 2: a timed rally only -- the card treats a rally as timed when clock is there)
    clock = timed() and { date = wt.dateText(R.clock.t), time = wt.hm(R.clock.t) } or nil,
    roadPenaltyS = timed() and rally.roadPenaltyS(R) or nil,
    canSkip = (phase == 'transit' or phase == 'toStop') and M.canSkip() or nil,
    lateSPerMin = timed() and (R.lateSPerMin or rally.LATE_S_PER_MIN) or nil,
    earlySPerMin = timed() and (R.earlySPerMin or rally.EARLY_S_PER_MIN) or nil,
    earlyPenalty = timed() and settings.get('earlyPenalty') == true or nil,
  }
end

-- The rally's Results tab: your best finished rally against the real National totals. nil with none.
-- (additions A) A timed rally finished since its road penalties are kept per pass (rally.finished's roadKept): its
-- passes ({ ss, timeS, roadS }), its stops checked in at a cost and its road penalty total, for the full rally's
-- strip. An untimed rally, or one finished before this, has none of them: the strip is as it was.
function M.resultsFor(id)
  local list = M.finishedList(id)
  local best = rally.bestFinished(list)
  if not best then return nil end
  local st = rally.finishedStanding(best, events.boards(id))
  local kept = best.roadKept == true
  return { totalS = best.totalS, mode = best.mode, class = best.class, car = best.car, date = best.date,
    unclassified = best.unclassified, pos = st and st.pos, of = st and st.of, classPos = st and st.classPos,
    classOf = st and st.classOf, count = #list, passes = kept and best.passes or nil, stops = kept and best.stops or nil,
    roadPenaltyS = kept and tonumber(best.roadPenaltyS) or nil }
end

-- (the level left, the mod switched off: the game's own recovery back whatever happens)
function M.release()
  M.block(false)
  pcall(trafficEnd)
  runner.keepDamage(false)
end

return M
