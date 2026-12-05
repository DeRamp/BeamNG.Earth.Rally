-- earthRally/runner: one timed run of a stage, through its controls as in a real rally: arrival time control
-- (ATC), start, flying finish, stop control.
--
--   travel     the car to the ATC (else the start; a BeamNG.Earth teleport when it is far), the world loaded
--   anchor     the world's origin moved to the stage's centre, so no world shift happens during the run for any
--              stage up to ~26 km across (BeamNG.Earth shifts the world 15-16 km from its origin)
--   build      the stage line (the recce, else the line matched to BeamNG.Earth's roads) put into game coordinates
--              now, the rally engine's files written and loaded: its co-driver calls the pacenotes
--   place      the car 40 m before the ATC (25 m before the start line where the map has no ATC), the
--              controls' boards and tents put down
--   toAtc      drive to the ATC (the game's route arrows show the way); the car is braked in its zone and checked
--              in once stopped: its start time is the next half minute (hh:mm:00 / :30) at least 30 s on (the rally
--              clock). Driving past it to the start is a missed time control (+60 s)
--   toStart    drive to the start line; braked to a stop on it, then held there (brake, clutch on a manual, the car's
--              launch control where it has one) until GO
--   waitStart  wait for the start time; the co-driver: 30 s, 10 s, 5..1, go. Moving off before it is a jump start
--              (+10 s); reaching the line after it is late (+10 s a minute, and the next half minute)
--   running    the stage clock from the start time (game time: a pause stops it); a sound at the flying finish,
--              where the clock stops, the notes stop and the time is kept in earthRally/results
--   toStop     drive on to the stop control; braked to a stop in its zone
--   finished   the boards, the rally engine and the stage layout taken away
-- (Without an ATC the start time is a few seconds after the car stops on the line.)
--
-- Everything is kept as lat / lon and put into game coordinates again whenever the world's origin moves, so the
-- clock and the finish never go wrong; the co-driver's own copy is not moved yet (milestone 5), and the run's
-- checks say whether that happened.
local geo = require('earthRally/geo')
local props = require('earthRally/props')
local earth = require('earthRally/earthAdapter')
local rallyA = require('earthRally/rallyAdapter')
local writer = require('earthRally/stageWriter')
local events = require('earthRally/events')
local menu = require('earthRally/menu')
local settings = require('earthRally/settings')
local hudFrame = require('earthRally/hudFrame')
local stats = require('earthRally/stats')   -- anonymous stats, only with the player's yes (+stats)
local dressing = require('earthRally/dressing')
local junctions = require('earthRally/junctions')
local online = require('earthRally/online')
local stageWx = require('earthRally/stageWeather')   -- (plan G) the stage page's weather pick
local surface = require('earthRally/surface')       -- what the tyres are on, for the stage's surface line
local liveRecce = require('earthRally/liveRecce')   -- a stage with no line (or a stale one): recced as it is driven

local M = {}
local logTag = 'earthRally'

M.TRAVEL_IF_FARTHER_M = 300
M.ANCHOR_CLOSE_M = 500         -- the origin already this close to the stage's centre: left where it is
M.ANCHOR_WAIT_S = 25
M.COUNTDOWN_S = 5
M.JUMP_START_M = 1.5
M.JUMP_START_PENALTY_S = 10
M.PUT_STEP_M = 3              -- moved further than this in one frame on the line: put there (a rewind, a reset), not driven
M.LINE_BEFORE_START_M = 30     -- of the recce kept before the start line
M.CAR_BEHIND_LINE_M = 4
M.Z_BELOW_POSE_M = 0.5         -- the road under the car's reference point
M.FINISH_OFF_M = 40            -- across the finish this close to the line: finished
M.FINISH_OFF_GAP_M = 150       -- ... this close where the line there is the organisers' (no road on the map)
-- (shared with events.timedSpan, which measures a line start to flying finish for the menu as this times it)
M.TIMING_RUN_OUT_M = events.TIMING_RUN_OUT_M   -- the timing line carried on past the recce's end (a recce may stop short of the finish)
M.CONTROL_ON_LINE_M = events.CONTROL_ON_LINE_M -- a start / finish control this close to the line is where it is on the line
M.OFF_ROUTE_M = 60
M.RUNTIME_DIR = '/earthRally/runtime/'
M.MAX_REBASE_M = 16000
M.FACE_AHEAD_M = 25            -- the car faces the stage line this far ahead (a few metres of recce can wobble)
M.TELEPORT_SETTLE_S = 2        -- BeamNG.Earth sets the car down a moment after the world is ready: wait for it
M.ATC_MAX_FROM_START_M = 1500  -- an ATC farther from the start than this is not this stage's (left out)
M.STOP_MAX_FROM_FINISH_M = 3000
M.CAR_BEFORE_ATC_M = 40
M.CAR_BEFORE_START_M = 25      -- no ATC, full time controls: the car set down this far before the start line, which
                               -- is OUTSIDE its zone (START_ZONE_BEFORE_M, 12), so the player drives up when they
                               -- are ready rather than being counted down where they were put. Kept under
                               -- LINE_BEFORE_START_M (30), which is all the line there is before the start.
M.MOVED_OFF_M = 3              -- the car counts as having been driven once it is this far from where it was placed
M.NO_SET_DOWN_M = 150          -- a car driven to within this of the ATC is not moved ...
M.DRIVEN_THERE_MIN_M = 15      -- ... unless it is this near or nearer, when it is set down before the control.
                               -- A car standing on the control is stopped inside its zone, so the check-in fires at
                               -- once and the drive up to it never happens (in game, 2026-11-13: `run: toAtc` and
                               -- `Checked in` 0.03 s apart, the car having respawned beside the ATC). Derived from
                               -- CONTROL_RADIUS_M (12) and a few metres over, not picked: the band between this and
                               -- NO_SET_DOWN_M is where a player who drove up and parked keeps the spot they chose,
                               -- and every metre added to it is a player moved who did not ask to be.
-- Route to start (GitHub #19): the stage loaded as the car drives up to it, as Run stage would have it but with the
-- car left where the player drove it. Armed by the route; the run starts once the car is APPROACH_M (straight line)
-- from the ATC (the start with none). Not from farther: a run moves the world's origin to the stage, puts its route
-- arrows on the game's road map and its boards on the road there, and BeamNG.Earth streams that map in only round
-- the car. 1 km is about 30 s at 120 km/h, time to load before the car reaches the control.
M.APPROACH_M = 1000
M.APPROACH_POLL_S = 0.5        -- (looked at this often)
M.APPROACH_LEAVE_M = 2000      -- a stage loaded that way and driven away from, before checking in: unloaded
M.GPS_HANDOVER_M = 250         -- ... and BeamNG.Earth's GPS, which planned the way, leads until this close
M.GPS_SAME_M = 100             -- the GPS's destination this close to the stage's: still our route
M.LANDMARK_OFF_M = 15          -- a junction or bridge this close to the stage line is on it
M.CONTROL_RADIUS_M = 12        -- stopped this close to a control's board: checked in
M.STOP_CONTROL_RADIUS_M = 25
M.STOPPED_MS = 1.0
M.START_ZONE_BEFORE_M = 12     -- stopped this far before the start line (or less), beside it: on the line
M.START_ZONE_OFF_M = 8
M.START_NEAR_M = 100     -- (on the way to the start: the distance by the stage's line only this near the start)
M.START_GAP_S = 30             -- the start time at least this long after checking in at the ATC: the next half
                               -- minute mark (hh:mm:00 or hh:mm:30) from there, so the wait is 30-60 s
M.LATE_GAP_S = 10              -- late at the start: the next half-minute mark at least this far on
M.LIAISON_MS = 10              -- the drive from the ATC to the start line timed at this speed (36 km/h) ...
M.ROAD_FACTOR = 1.3            -- ... over the straight distance times this (the road winds) ...
M.STOP_ALLOW_S = 20            -- ... plus this to stop on the line: a far ATC gets more than START_GAP_S
M.MUTE_PAD_M = writer.MUTE_PAD_M   -- no notes this far either side of a stretch with no road on the map: the
                               -- stage writer's own, so the corner count kept with a line (lineStats.lua) mutes
                               -- the same stretches this run does
M.TIDY_AFTER_S = 8             -- the stage's boards and co-driver taken away this long after it is done
M.START_LINE_SHOW_M = 250      -- the start line drawn on the road while the car is this close to it
M.NO_ATC_START_S = 12          -- without an ATC: the start this long after stopping on the line (the 10 s call fits).
                               -- Open for the user: a real start minute instead, as checking in at an ATC gives,
                               -- would be what a rally does; 12 s is friendlier on a stage with no controls at
                               -- all. The guard above is the same either way (docs/notes-1.3.0.md #1).
M.LATE_PENALTY_S = 10          -- a minute (or part) late at the start
M.MISSED_TC_PENALTY_S = 60     -- the ATC driven past without stopping at it
M.BRAKE_LEVEL = 0.30           -- the brake in a control zone and on the start line (0..1; the player can add more)
M.ZONE_HOLD_S = 1.5            -- stopped on the start line this long before the wait for the start time begins
M.FOLLOW_BACK_M = 150          -- the car's progress looked for this far behind ...
M.FOLLOW_AHEAD_M = 600         -- ... and this far ahead of where it was along the stage line
M.ROUTE_REFRESH_S = 5          -- the route arrows planned again this often (BeamNG.Earth's road map changes as you go)
M.RESET_PENALTY_S = 5          -- each of the game's car resets during the timed stage (setting resetPenalty). (bug sweep
                               -- A2, the owner: as the game's rally mode, gameplay/rally/recoveryClockAdvance.lua:
                               -- 5 s a recovery on a special stage, repaired or not; a flip free)
M.BACK_ON_ROAD_PENALTY_S = 5   -- each Back on the road during the timed stage (the owner, 2026-11-19)
M.RESET_DEBOUNCE_S = 0.5       -- (one reset can be heard more than once)
M.RESET_AFTER_MOVE_S = 2       -- (no reset counted this soon after the world's origin moved: not the player's)
M.OFF_ROUTE_CLEAR_M = 40       -- (where the line is the organisers': off route from OFF_ROUTE_M, back within this)
-- Off route where the line follows the road (a recce, or matched to the map's roads: within a metre or so of the
-- road's middle): off the road and away, not only on a wrong road 60 m off as in 1.2.0, which never showed for a car
-- off the track (in game, 2026-11-13). Back on the route within OFF_ROUTE_ON_ROAD_CLEAR_M (no flicker at the edge).
M.OFF_ROUTE_ON_ROAD_M = 20
M.OFF_ROUTE_ON_ROAD_CLEAR_M = 12
M.TRAFFIC_HOLD_S = 1           -- traffic and parked cars kept away this often during the stage
M.LAYOUT_HOLD_S = 1            -- the stage layout put back this often if the game's plain layout came back
-- The layouts the hold puts ours back over: the plain driving ones the game or BeamNG.Earth put back on their own (a
-- car reloaded or replaced mid-stage), and the one before the run. Any other is the game's for the moment and left
-- alone: the radial menu's 'radial' (quickAccess.lua puts the one before it back when the menu closes), the garage,
-- photo mode, a mission (in game, 2026-11-13: the hold fought the radial menu).
M.HOLD_OVER = { freeroam = true, beamngEarth = true, beamngEarthMP = true }
M.LAYOUT_CHECK_S = 2           -- the layout on screen logged this long after ours was put on (the UI switches later)
-- The apps the stage layout must carry for the HUD to show (the check logged at each run).
M.STAGE_APPS = { 'earthRallyHud', 'earthRallyResults', 'rallyCountdown', 'rallyStageTiming', 'rallyStageProgress',
  'rallyVisualPacenotes' }
M.RECOVER_UP_M = 0.5           -- a car put back on the road / upright: this far above the ground
M.RESULTS_CLOSE_M = 100        -- the results card closes once the car is driven this far from where it stopped ...
M.RESULTS_RALLY_CLOSE_M = 600  -- a full rally's card: closed once the car is this far from where it opened
M.RESULTS_TIMEOUT_S = 120      -- ... or after this long
M.uiHidden = false             -- a game menu is up: the HUD draws nothing (main.lua's onUiChangedState sets it)
-- The stage dressing (1.4.0: dressing.lua plans it, props.lua puts it down by the car's distance along the line),
-- planned once at the stage's start from the matched file's junctions (the auto recce's: the live road map is not
-- looked at for it, the user, 2026-11-14). The switch, until Settings has one (UI: the menus' ground, mock-up first),
-- read at each stage's start.
M.DRESSING = true
M.SOUND_STOPPED = 'event:UI_Checkpoint'
M.SOUND_FINISH = 'event:UI_CountdownGo'

local run = nil
local approach = nil           -- Route to start armed: { event, stage, lat, lon, kind, t } (M.armApproach)
local speed, freeze            -- (below: the car's speed, the game's freeze)

-- (the rally-loop plan) A timed full rally's clock, set by rallyRun.lua: { now = fn() -> its local time (s since
-- 1970, worldTime.lua) or nil, shift = fn(s) (moved on: the start-line skip) }. nil: no timed rally.
M.rallyClock = nil
local function rallyNow()
  local rc = M.rallyClock
  if not (rc and rc.now) then return nil end
  local ok, t = pcall(rc.now)
  return ok and type(t) == 'number' and t or nil
end

-- The rally clock (seconds of the day): a timed rally's own clock; else the game's time of day when the run began,
-- carried on with game time (so a pause stops it, as the stage clock).
local function todNow()
  local t = rallyNow()
  if t then return t % 86400 end
  local env = rawget(_G, 'core_environment')
  local ok, tod = pcall(function() return env and env.getTimeOfDay and env.getTimeOfDay() end)
  if ok and type(tod) == 'table' and tonumber(tod.time) then return ((tod.time + 0.5) % 1) * 86400 end
  return os.time() % 86400
end
function M.clock()
  if not (run and run.clockBase) then return nil end
  -- (a timed rally's run: the rally clock itself, from the midnight of the day the run began, so the clocks agree
  -- however the rally's moves it -- the wait for a due minute, its skip)
  if run.rcDay then
    local t = rallyNow()
    if t then return t - run.rcDay end
  end
  return run.clockBase + run.clockRun
end
-- (a timed rally) A run's clock reading (M.clock, a start time) as the rally clock's local time, or nil.
function M.rallyTimeOf(c)
  if not (run and run.rcDay and type(c) == 'number') then return nil end
  return run.rcDay + c
end
function M.formatClock(t)
  if not t then return '--:--:--' end
  t = math.floor(t + 0.5) % 86400
  return string.format('%02d:%02d:%02d', math.floor(t / 3600), math.floor(t / 60) % 60, t % 60)
end


-- A message: the game's toasts (guihooks 'toastrMsg', as gameplay/lowPerformance.lua), BeamNG.Earth's notify line
-- without them. kind: 'info' / 'success' / 'warning' / 'error'; title: its first line (else 'Earth Rally').
function M.say(text, s, kind, title)
  local gh = rawget(_G, 'guihooks')
  if gh and gh.trigger then
    -- (label: the toast's id there; one shared id would replace each toast with the next)
    pcall(gh.trigger, 'toastrMsg', { type = kind or 'info', title = title or 'Earth Rally', msg = text,
      label = 'earthRally: ' .. tostring(title) .. ': ' .. tostring(text), config = { timeOut = math.floor((s or 4) * 1000) } })
  else
    earth.notify((title and (title .. ': ') or '') .. text, s or 4)
  end
  log('I', logTag, (title and (title .. ': ') or '') .. text)
end
local function say(text, s, kind, title) M.say(text, s, kind, title) end
function M.state() return run and run.state or 'idle' end
function M.current() return run end

local function fail(why)
  if not run then return end
  run.state, run.error = 'failed', why
  pcall(stageWx.giveBack)   -- (plan G: a run that never got going keeps no weather pick on the world)
  pcall(stats.stageEnded, run, 'failed')
  say(why, 8, 'error', 'Earth Rally: run stopped')
end

-- The stage line (a recce, or the map line matched to the roads: { points = { {lat, lon, alt}... } }) cut round the
-- stage: from a little before the start control to the end.
local function stageLatLon(stage, source)
  -- (a matched line that doubles back on itself -- out along a spur and back -- has the excursion dropped: geo.foldBacks)
  local pts, folds = geo.dropFoldBacks(source.points)
  if folds > 0 then log('I', logTag, string.format('stage line: %d points of out-and-back dropped', folds)) end
  local o = pts[1]
  local function flat(lat, lon)
    return { x = geo.metres(o[1], o[2], o[1], lon) * (lon < o[2] and -1 or 1),
             y = geo.metres(o[1], o[2], lat, o[2]) * (lat < o[1] and -1 or 1) }
  end
  local line = {}
  for i, p in ipairs(pts) do line[i] = flat(p[1], p[2]) end
  local cum = geo.cumulative(line)
  local function along(ctl, default)
    if not ctl then return default end
    local _, _, s, off = geo.locate(line, cum, flat(ctl.lat, ctl.lon))
    if off > events.CONTROL_OFF_LINE_M then return default end
    return s
  end
  local total = cum[#cum]
  local startS = along(stage.controls and stage.controls.start, 0)
  local finishS = along(stage.controls and stage.controls.ff, total)
  if finishS <= startS + 100 then startS, finishS = 0, total end
  local first = math.max(0, startS - M.LINE_BEFORE_START_M)
  local out = {}
  for i, p in ipairs(pts) do
    if cum[i] >= first then out[#out + 1] = p end
  end
  return out, startS - first, finishS - first
end

-- (the stage line in game coordinates, for the world's origin now)
local function project()
  local pts = {}
  for i, p in ipairs(run.latlon) do
    local x, y, z = earth.toGame(p[1], p[2], (p[3] or 0) - M.Z_BELOW_POSE_M)
    if not x then return false end
    -- (gap: a stretch of a matched line with no road on the map, the organisers' line there: no notes on it)
    pts[i] = { x = x, y = y, z = z, gap = p[4] == 1 or nil, unread = p[5] == 1 or nil }
  end
  local recceEnd = geo.cumulative(pts)
  recceEnd = recceEnd[#recceEnd]
  run.lineEndM = recceEnd      -- (past it, the timing run-out: no notes; buildNotes's gaps, a recce that stops short)
  pts = geo.extend(pts, M.TIMING_RUN_OUT_M, false)
  run.line, run.cum = pts, geo.cumulative(pts)
  -- the start and the flying finish where their controls are along the line (the finish may lie past the recce's
  -- end, on the run-out), else where the recce put them
  local scale = recceEnd / math.max(1, run.latlonLength)
  run.startM, run.finishM = run.startFlat * scale, run.finishFlat * scale
  local ctl = run.stage.controls or {}
  local function at(c)
    if not c then return nil end
    local x, y = earth.toGame(c.lat, c.lon, 0)
    if not x then return nil end
    local _, _, s, off = geo.locate(pts, run.cum, { x = x, y = y })
    return off <= M.CONTROL_ON_LINE_M and s or nil
  end
  run.startM = at(ctl.start) or run.startM
  local f = at(ctl.ff)
  if f and f > run.startM + 100 then run.finishM = f end
  -- (a flying finish on a stretch with no road on the map: the line there is the organisers', maybe well off the road)
  local fi = geo.segAt(run.cum, run.finishM)
  run.finishInGap = false
  for k = math.max(1, fi - 10), math.min(#pts, fi + 10) do if pts[k].gap then run.finishInGap = true end end
  return true
end

-- The camera reset (as the game's own camera reset key): asked for after the world's origin moves and after the car is
-- moved, when a chase camera's own smoothing still follows the old place. Done the next frame and again a little
-- later, once the car has settled. pending: { seconds from now... }.
local camResets = {}
function M.resetCameraSoon()
  camResets[#camResets + 1] = 0.05
  camResets[#camResets + 1] = 0.6
end
local function camUpdate(dt)
  if #camResets == 0 then return end
  local due = false
  for i = #camResets, 1, -1 do
    camResets[i] = camResets[i] - dt
    if camResets[i] <= 0 then table.remove(camResets, i) due = true end
  end
  if due then
    local cam = rawget(_G, 'core_camera')
    if cam and cam.resetCamera then pcall(cam.resetCamera, 0) end
  end
end
M._camUpdate = camUpdate

-- Put the car at pos facing along dir (game coordinates; dir may climb or fall), as the game's own start positions do
-- (gameplay/race/startPosition.lua: quatFromDir(forward, up), turned half round for the vehicle's frame).
function M.placeCar(veh, pos, dir)
  local l = math.sqrt(dir.x * dir.x + dir.y * dir.y + (dir.z or 0) ^ 2)
  if l < 1e-6 then return false end
  -- (#80) setPositionRotation puts the car back in its built shape -- a repair. While damage is kept (a skip, a
  -- rally), moved by the game's safeTeleport without its reset instead (it turns the car 180 degrees itself).
  local sp = rawget(_G, 'spawn')
  if M.keepingDamage() and sp and type(sp.safeTeleport) == 'function' then
    -- (the game's own function, not our wrapper: our moves are not counted as BeamNG.Earth's set-downs kept)
    local tp = M.keepOrig() or sp.safeTeleport
    local ok = pcall(tp, veh, vec3(pos.x, pos.y, pos.z),
      quatFromDir(vec3(dir.x / l, dir.y / l, (dir.z or 0) / l), vec3(0, 0, 1)), nil, nil, false, nil, false)
    if ok then M.resetCameraSoon() return true end
  end
  local q = quatFromEuler(0, 0, math.pi) * quatFromDir(vec3(dir.x / l, dir.y / l, (dir.z or 0) / l), vec3(0, 0, 1))
  veh:setPositionRotation(pos.x, pos.y, pos.z, q.x, q.y, q.z, q.w)
  M.resetCameraSoon()
  return true
end

-- The direction from s along a line to FACE_AHEAD_M further on (with the climb).
local function aheadDir(line, cum, s)
  local a = geo.pointAt(line, cum, s)
  local b = geo.pointAt(line, cum, s + M.FACE_AHEAD_M)
  return { x = b.x - a.x, y = b.y - a.y, z = (b.z or 0) - (a.z or 0) }, a
end

-- The run's screen layout (settings/ui_apps/.../earthRallyStage: BeamNG.Earth's own with the game's rally apps and
-- our HUD apps), and back to the one before when the run ends.
M.STAGE_LAYOUT = 'earthRallyStage'
-- (the owner, 2026-12-01: "drop the mini map from driving on stage, you can keep it for transits" / "it can turn off
-- when you pull into a time control, or if it has none it will be at the start line") The same layout with the game's
-- mini map, for the drive in: until the car is at the time control, or the start line on a stage with none. Both are
-- ours: everything that keeps the stage layout on keeps either.
M.APPROACH_LAYOUT = 'earthRallyApproach'
function M.isOurLayout(name) return name == M.STAGE_LAYOUT or name == M.APPROACH_LAYOUT end

-- Pure: the layout a run wants now. The map stays while the car drives to the time control (not one loaded at its
-- board, checkInNow / atcStill: it is there), or to the start line on a stage with no time control (noAtcPath);
-- from there on, the stage layout without it.
-- Once off, it stays off for the run (mapOff, set by the caller): a car stopped at the board when the stage loaded and
-- then nudged forward is not shown the map again. After the finish it is back for the road on (the transit).
function M.layoutFor(r)
  if type(r) ~= 'table' then return M.STAGE_LAYOUT end
  if r.state == 'finished' then return M.APPROACH_LAYOUT end
  if r.mapOff then return M.STAGE_LAYOUT end
  if r.state == 'toAtc' and not r.checkInNow and not r.atcStill then return M.APPROACH_LAYOUT end
  if r.state == 'toStart' and r.noAtcPath then return M.APPROACH_LAYOUT end
  return M.STAGE_LAYOUT
end

-- The game state's layout now (core_gamestate), or nil.
local function stateLayout()
  local gs = rawget(_G, 'core_gamestate')
  if not (gs and gs.getGameState) then return nil end
  local ok, cur = pcall(gs.getGameState)     -- (J65: no closure made each second)
  return ok and type(cur) == 'table' and cur.appLayout or nil
end

-- Pure: a line on the layout the UI has on screen, from the game state's layout name and the game's current layout
-- (ui_appLayouts.getCurrentLayout(): { type, filename, apps = { { appName }... } }), and the apps of STAGE_APPS it
-- lacks (empty when it is ours and complete). 1.2.1 in game: the layout file installed had none of the HUD apps
-- (tools/install.py wrote its 1.1.0 layout over ours), so nothing but the pacenote cards showed.
function M.layoutReport(stateName, cur)
  if type(cur) ~= 'table' then
    return string.format('game state %s; on screen: unknown (no ui_appLayouts)', tostring(stateName)), nil
  end
  local have = {}
  for _, a in ipairs(type(cur.apps) == 'table' and cur.apps or {}) do
    if type(a) == 'table' and a.appName then have[a.appName] = true end
  end
  local missing = {}
  for _, n in ipairs(M.STAGE_APPS) do if not have[n] then missing[#missing + 1] = n end end
  local text = string.format('game state %s; on screen: %s (%s, version %s), %d apps; %s', tostring(stateName),
    tostring(cur.type), tostring(cur.filename), tostring(cur.version), #(type(cur.apps) == 'table' and cur.apps or {}),
    #missing == 0 and 'all the stage apps there' or ('missing: ' .. table.concat(missing, ', ')))
  return text, missing
end

local function logLayout()
  local ui = rawget(_G, 'ui_appLayouts')
  local okC, cur = pcall(function() return ui and ui.getCurrentLayout and ui.getCurrentLayout() end)
  local text, missing = M.layoutReport(stateLayout(), okC and cur or nil)
  if cur and type(cur) == 'table' and not M.isOurLayout(cur.type) then
    log('W', logTag, 'stage layout NOT on screen: ' .. text)
  elseif missing and #missing > 0 then
    log('W', logTag, 'stage layout on screen WITHOUT the HUD apps (an old layout file installed?): ' .. text)
  else
    log('I', logTag, 'stage layout: ' .. text)
  end
  return text, missing
end
M._logLayout = logLayout

local function layoutOn()
  local gs = rawget(_G, 'core_gamestate')
  if not (gs and gs.setGameState and gs.getGameState) or run.oldLayout then return end
  run.oldLayout = stateLayout() or 'beamngEarth'
  if M.isOurLayout(run.oldLayout) then run.oldLayout = 'beamngEarth' end
  run.layoutWant = M.layoutFor(run)
  if run.layoutWant == M.STAGE_LAYOUT then run.mapOff = true end
  if run.oldLayout ~= run.layoutWant then pcall(gs.setGameState, nil, run.layoutWant) end
  run.layoutCheckIn = M.LAYOUT_CHECK_S
  -- BeamNG.Earth's own strips off screen for the stage: the HUD shows what they carried, in its own panel.
  -- stripsHeld means "we asked", not "every strip took": holdStrips asks for two and can get one, and the one it got
  -- still has to be given back. (1.2.5 released only when both took, so a half-held strip stayed off screen for the
  -- rest of the session -- and BeamNG.Earth leaves its own imgui drawing out while it believes an app has the strip,
  -- so that is its connection banner gone, with the "server not running" message in it.)
  run.stripsHeld = true
  local held = earth.holdStrips(true)
  log('I', logTag, string.format('stage layout put on (was %s; game state now %s)%s', tostring(run.oldLayout),
    tostring(stateLayout()), held and "; BeamNG.Earth's strips off screen" or ''))
end
local function layoutOff()
  local gs = rawget(_G, 'core_gamestate')
  if run and run.oldLayout and gs and gs.setGameState then
    local back = not M.isOurLayout(run.oldLayout) and run.oldLayout or 'beamngEarth'
    pcall(gs.setGameState, nil, back)
    log('I', logTag, 'stage layout off: ' .. tostring(back) .. ' back')
  end
  -- (outside the check above: the strips go back even when the layout never went on)
  if run and run.stripsHeld then
    earth.holdStrips(false)
    run.stripsHeld = nil
  end
  if run then run.oldLayout = nil end
end

-- (#58, #69) The stage layout put on while a rally's question is up with no stage's layout on screen ("Load the
-- stage?" at the time control's board, Recover? on a transit): the question's card is the results app, which only
-- the stage layout has. Put back to what it was when the question goes (on = false); left alone when a run has its
-- own layout on, or ours is up already.
local askOld = nil
function M.askLayout(on)
  local gs = rawget(_G, 'core_gamestate')
  if not (gs and gs.setGameState) then return end
  if on then
    if askOld or (run and run.oldLayout) then return end
    local cur = stateLayout()
    if M.isOurLayout(cur) then return end
    askOld = cur or 'beamngEarth'
    pcall(gs.setGameState, nil, M.STAGE_LAYOUT)
    log('I', logTag, 'stage layout put on for a rally question (was ' .. tostring(askOld) .. ')')
  elseif askOld then
    local back = askOld
    askOld = nil
    if M.isOurLayout(stateLayout()) and not (run and run.oldLayout) then pcall(gs.setGameState, nil, back) end
    log('I', logTag, 'stage layout off after a rally question: ' .. tostring(back) .. ' back')
  end
end

-- Pure: whether the hold puts the stage layout back over `name` (the game state's layout now; oldLayout: the one before
-- the run).
function M.holdOver(name, oldLayout)
  if name == nil or M.isOurLayout(name) then return false end
  return M.HOLD_OVER[name] == true or name == oldLayout
end

-- The car keeps its damage across BeamNG.Earth's teleport (1.7.0, the full rally: damage stays with you until
-- service). Earth sets the car down on the new ground with spawn.safeTeleport(..., resetVehicle = true)
-- (beamngEarth/core.lua placePlayer, fallGuard), which puts every node back where the car was built: a repair. While
-- this is on, a safeTeleport of the player's car is made with resetVehicle = false -- the way our own recovery and
-- the game's flip upright move a car, damage kept. On from the teleport until the stage is placed (stepPlace) or
-- KEEP_DAMAGE_S at most (a slow world load can hold the set-down for minutes); the game's own function put back after.
M.KEEP_DAMAGE_S = 300
local keepWrap = nil      -- { orig, untilT }
local wallClock = rawget(os, 'clockhp') or os.clock

function M.keepDamage(on)
  local sp = rawget(_G, 'spawn')
  if not on then
    if keepWrap and sp and sp.safeTeleport == keepWrap.fn then sp.safeTeleport = keepWrap.orig end
    keepWrap = nil
    return
  end
  if not (sp and type(sp.safeTeleport) == 'function') then
    if keepWrap then keepWrap.untilT = wallClock() + M.KEEP_DAMAGE_S end
    return
  end
  if keepWrap then
    keepWrap.untilT = wallClock() + M.KEEP_DAMAGE_S
    if sp.safeTeleport == keepWrap.fn then return end
    -- (#80: the game's spawn.safeTeleport replaced since it was wrapped -- a reload: wrapped again, or nothing is kept)
    log('W', logTag, 'keep damage: spawn.safeTeleport was replaced: wrapped again')
    keepWrap = nil
  end
  local orig = sp.safeTeleport
  local w = { orig = orig, untilT = wallClock() + M.KEEP_DAMAGE_S }
  local function idOf(v)
    local ok, id = pcall(function() return v:getId() end)
    if ok and id then return id end
    ok, id = pcall(function() return v:getID() end)
    return ok and id or nil
  end
  w.fn = function(veh, pos, rot, a, b, c, d, resetVehicle, ...)
    local pv = getPlayerVehicle and getPlayerVehicle(0)
    local pid, vid = pv and idOf(pv), veh and idOf(veh)
    local same = pv ~= nil and veh ~= nil and (pv == veh or (pid ~= nil and pid == vid))
    local on = wallClock() < w.untilT or (run and run.inRally) or false
    if same and on then
      w.caught = (w.caught or 0) + 1
      if resetVehicle ~= false then log('I', logTag, 'keep damage: a set-down of the car kept its damage') end
      resetVehicle = false
    elseif same and resetVehicle ~= false then
      -- (#80: why a reset went through -- the log of the next skip says)
      log('I', logTag, 'keep damage: a set-down of the car let through (not keeping now)')
    end
    return orig(veh, pos, rot, a, b, c, d, resetVehicle, ...)
  end
  sp.safeTeleport = w.fn
  keepWrap = w
end
function M.keepingDamage() return keepWrap ~= nil end
function M.keepOrig() return keepWrap and keepWrap.orig or nil end
function M.keepCaught() return keepWrap and keepWrap.caught or 0 end

-- The stage's own ATC (stage.controls.atc), or nil: one at least 5 m and at most ATC_MAX_FROM_START_M from the start,
-- and not ON the stage. (Bug sweep A10) An ATC the data puts after the start -- within ATC_ON_STAGE_M of the map's
-- line, past the start along it by more than a control's zone, and no further along than a road from the start could
-- take it (twice the straight distance: a stage that loops back by its ATC much later is not this) -- is a slip in the
-- organisers' pins. Set down "40 m before" it, the car landed 40 m into the stage facing back. Left out: the stage
-- runs as one with no ATC, from its start.
M.ATC_ON_STAGE_M = 20
function M.stageAtc(stage)
  local ctl = stage and stage.controls or {}
  local atc = ctl.atc
  local st = ctl.start or (stage and stage.line and stage.line[1] and { lat = stage.line[1][1], lon = stage.line[1][2] })
  if not (atc and st) then return nil end
  local d = geo.metres(atc.lat, atc.lon, st.lat, st.lon)
  if d > M.ATC_MAX_FROM_START_M or d < 5 then return nil end
  local L = stage.line
  if type(L) == 'table' and #L >= 2 then
    local o = L[1]
    local function flat(lat, lon)
      return { x = geo.metres(o[1], o[2], o[1], lon) * (lon < o[2] and -1 or 1),
               y = geo.metres(o[1], o[2], lat, o[2]) * (lat < o[1] and -1 or 1) }
    end
    local xy = {}
    for i, q in ipairs(L) do xy[i] = flat(q[1], q[2]) end
    local cum = geo.cumulative(xy)
    local _, _, sa = geo.locate(xy, cum, flat(st.lat, st.lon))
    local _, _, aa, aoff = geo.locate(xy, cum, flat(atc.lat, atc.lon))
    if aa > sa + M.CONTROL_RADIUS_M and aa - sa <= 2 * d + M.ATC_ON_STAGE_M and aoff <= M.ATC_ON_STAGE_M then
      return nil
    end
  end
  return atc
end

local function carPos()
  local veh = getPlayerVehicle and getPlayerVehicle(0)
  if not veh then return nil end
  local p = veh:getPosition()
  return { x = p.x, y = p.y, z = p.z }, veh
end

-- opts.drivenIn: { lat, lon } of the ATC / start the car is being driven up to (the approach below): never a
-- teleport, and the car is not set down where it arrives (stepPlace).
-- opts.rally (1.7.0, the full rally: rallyRun.lua): the stage is a pass of a rally in progress. Its time goes to
-- M.onFinished, not to the stage's own results and boards; recovery is the rally's (no reset penalty); the results
-- card is the rally's (run.rally, set by rallyRun). opts.ssLabel: the pass's SS label ('SS4').
-- opts.noOnline: never sent to the online board (the self-test's scripted runs).
-- opts.keepDamage: BeamNG.Earth's teleport sets the car down repaired (its placePlayer resets the vehicle); for a
-- rally the car keeps its damage across it (M.keepDamage).
function M.start(event, stage, opts)
  local drivenIn = opts and opts.drivenIn
  -- (Run stage pressed: a Route to start armed for any stage is done with, whether this start goes ahead or not --
  --  a refused Run stage on another stage must not leave the first one loading itself as the car passes)
  if not drivenIn then M.disarmApproach('Run stage') end
  if run and run.state ~= 'finished' and run.state ~= 'failed' then return false, 'a run is under way' end
  local ok, why = earth.check()
  if not ok then return false, why end
  ok, why = rallyA.check()
  if not ok then return false, why end
  local source, kind = events.stageLine(event.id, stage.id, stage)
  local lr = nil
  if not source then
    -- No line, or only a stale one (an older auto recce's): the stage is recced as it is driven (liveRecce.lua).
    -- It starts on the organisers' line, flagged as having no road (no notes), and the roads round the car are
    -- matched as they come in; what the walk cache already holds along the stage is matched at once.
    if not liveRecce.available() then
      return false, 'this stage has no line on the roads yet: drive its recce first'
    end
    local why
    lr, why = liveRecce.new(event, stage)
    if not lr then return false, why end
  end
  if not carPos() then return false, 'get in a car first' end
  M.abort(true)
  if lr then
    -- (the line's height before anything is matched: the car's, taken again at the stage in stepBuild)
    local okP, pose = pcall(earth.pose)
    liveRecce.setBaseAlt(lr, okP and type(pose) == 'table' and tonumber(pose.alt) or nil)
    pcall(liveRecce.readCache, lr)
    pcall(liveRecce.rematch, lr, true)
    pcall(liveRecce.save, lr)
    source, kind = lr.source, lr.final and 'matched' or 'live'
    events.setLive(event.id, stage.id, source)
    log('I', logTag, string.format('live recce: %s, read from the cache to %.0f m of %.0f m', stage.id,
      lr.reachM or 0, lr.total))
  end

  local latlon, startFlat, finishFlat = stageLatLon(stage, source)
  local flatLen = 0
  for i = 2, #latlon do flatLen = flatLen + geo.metres(latlon[i - 1][1], latlon[i - 1][2], latlon[i][1], latlon[i][2]) end
  run = {
    inRally = (opts and opts.rally) and true or nil,
    casual = (opts and opts.rally and opts.casual) and true or nil,   -- (a Casual rally's stage: resets cost, below)
    checkInNow = (opts and opts.checkInNow) or nil,
    event = event, stage = stage, state = 'travel', t = 0, latlon = latlon, latlonLength = flatLen, live = lr,
    liveSeen = lr and lr.version or nil,
    startFlat = startFlat, finishFlat = finishFlat,
    dir = M.RUNTIME_DIR .. event.id .. '__' .. stage.id, id = 'beamng_earth/earthRally/' .. event.id .. '/' .. stage.id,
    checks = { moveSource = earth.moveSource(), shifts = 0, notesCalledAfterShift = 0, notReadyS = 0,
               maxOffM = 0, notesCalled = 0, line = kind },
    oldRebase = earth.rebaseDistance(),
    clockBase = todNow(), clockRun = 0, realT = 0, resets = 0,
  }
  do
    local t = rallyNow()
    if t and run.inRally then run.rcDay = math.floor(t / 86400) * 86400 end
  end
  -- (plan G) the stage page's weather pick, set as a single stage loads (a rally sets its own: rallyRun.setWorld)
  -- (not the self-test's scripted runs, opts.noOnline: those keep the world's weather, so they repeat)
  if not run.inRally and not (opts and opts.noOnline) then pcall(stageWx.apply, event, stage) end
  -- the line it is timed on, kept with the time (events.addResult): its start and flying finish on it (a time is
  -- placed while the stage's line has those within a few metres: events.onLine), and its key as a record
  run.lineKey = events.lineKey(source, kind)
  local span = events.timedSpan(source, stage)
  run.lineStart, run.lineFinish = span and span.start, span and span.finish
  -- the online board (online.lua, when the player has it on): its run token asked for now, well before GO (the
  -- server's clock from the token must cover the stage time); the car's place from GO to the flying finish
  -- (a run recced as it is driven, a first pass: its line is not known until it is whole, and the board finds a
  --  stage by where its line starts and finishes, so the token is asked for with where the organisers' line starts,
  --  and the run sent with the whole line once the live recce has it: sendOnline, onlineLine)
  if not (opts and opts.noOnline) then
    local firstPass = (lr and not lr.final) and true or nil
    local okO, h = pcall(function()
      return online.runStart(online.stageDesc(event.name, stage.name, run.lineStart, run.lineFinish,
        span and span.lengthM), firstPass)
    end)
    run.online = okO and h or nil
  end
  -- its SS number (the stage's place in the rally's map), its SS label as the menu names it (menu.ssLabel: its
  -- passes from the itinerary, 'SS3' by map order with none, nil for a stage the itinerary never runs: the HUD
  -- says its name alone, never a made-up SS number), how many SS the rally has (the itinerary's counted passes, the
  -- map's stages with none) and the next stage (menu.nextStage: the itinerary's running order, else the map's)
  run.ssCount = menu.passCount(event) or #(event.stages or {})
  run.rallyOrder = menu.runOrder(event)       -- (stats: a rally attempt follows the running order)
  run.ssLabel = (opts and opts.ssLabel) or menu.ssLabel(event, stage.id) or false
  for i, st in ipairs(event.stages or {}) do
    if st == stage or st.id == stage.id then run.ss = i break end
  end
  local nx, ni = menu.nextStage(event, stage.id)
  if run.inRally then nx = nil end      -- (the rally's time card says what is next)
  if nx then
    run.nextStage = { id = nx.id, ss = ni, ssLabel = menu.ssLabel(event, nx.id) or false, name = nx.name,
      lengthM = nx.lengthM }
  end
  run.moveHandle = earth.onMoved(function(info) M._moved(info) end)

  -- the time controls round the stage (from the event's map), when they are near enough to be its own
  local ctl = stage.controls or {}
  run.atc = M.stageAtc(stage)
  if ctl.atc and not run.atc then
    log('I', logTag, stage.name .. ': its ATC is left out (too near or far from the start, or on the stage)')
  end
  local ff0 = ctl.ff or { lat = latlon[#latlon][1], lon = latlon[#latlon][2] }
  if ctl.stop and geo.metres(ctl.stop.lat, ctl.stop.lon, ff0.lat, ff0.lon) <= M.STOP_MAX_FROM_FINISH_M then
    run.stopCtl = ctl.stop
  end

  local s = run.atc and { run.atc.lat, run.atc.lon } or latlon[1]
  local p = earth.pose()
  if drivenIn then
    run.drivenIn, run.droveIn, run.gpsUntilM = drivenIn, drivenIn, M.GPS_HANDOVER_M
  elseif p and geo.metres(p.lat, p.lon, s[1], s[2]) > M.TRAVEL_IF_FARTHER_M then
    if opts and opts.keepDamage then M.keepDamage(true) end
    local tok, twhy = earth.teleport(s[1], s[2], stage.name .. (run.atc and ' ATC' or ' start'))
    if not tok then
      -- (bug sweep A16: the origin-move listener and the online board's run token let go too, or they outlive the run)
      M.keepDamage(false)
      M.release()
      run.online = nil
      fail('could not go to the start: ' .. tostring(twhy))
      return false, twhy
    end
    run.teleported = true
  end
  say(stage.name .. ': getting ready', 4, 'info', 'Earth Rally')
  return true
end

-- (#66) One look at the world's origin for everything that puts props down outside a run (atBoard's ATC boards,
-- sitesTick's sites left standing): one props.reset per shift, however many of them look in the same frame. The
-- sites left behind by a finished stage are dropped rather than put down again: the finish's places come from that
-- run's line, which no longer follows the world once the run has let go of it, so they would come back where the
-- old frame had them. True when the origin moved since the last look.
local seenAnchor = nil
local function worldShifted()
  local la, lo = earth.anchor()
  if not la then return false end
  local was = seenAnchor
  seenAnchor = { la, lo }
  if not was or (was[1] == la and was[2] == lo) then return false end
  props.dropLeft()
  props.reset()
  return true
end

-- The world's origin moved (earthAdapter): our line follows, and the co-driver's notes are rebuilt (#65, M.update,
-- once BeamNG.Earth's move is over).
M.NOTES_STALE_STATES = { place = true, toAtc = true, toStart = true, waitStart = true, running = true, toStop = true }
function M._moved(info)
  if not run then return end
  if run.state == 'running' or run.state == 'waitStart' or run.state == 'toStart' or run.state == 'toAtc' then
    run.checks.shifts = run.checks.shifts + 1
    run.shiftedAtNote = run.checks.notesCalled
    log('W', logTag, string.format('the world shifted during the run (%s, %s): the co-driver notes are rebuilt',
      tostring(info.purpose), tostring(info.source)))
  end
  if run.line then project() end
  if run.built and run.buildIn and M.NOTES_STALE_STATES[run.state] then run.notesStale = true end
  -- (put down again where they belong, in the new frame; seen here, so the trackers between runs do not do it again)
  props.dropLeft()
  props.reset()
  seenAnchor = nil
  worldShifted()
  run.lastMove = info
  run.movedAt = run.realT
end

local function setState(s)
  run.state, run.t = s, 0
  -- (on to the start: followed from the start, not from wherever the ATC leg left it -- a later part of the stage
  -- passing close by would read as over the line for a frame)
  if s == 'toStart' and run.startM then run.prevAlong = run.startM end
  log('I', logTag, 'run: ' .. s)
end

-- (#63) The car held still while the world's origin moves. The move needs the physics running: BeamNG.Earth commits
-- a new anchor only with them on (its core.lua turns a commit or resync away while the game is paused: vehicles move
-- only with physics running) and counts a rebase's second phase down on them. Under the loading screen's pause the
-- move sat until ANCHOR_WAIT_S gave up (the third drive, #58 / #63), so the screen's pause now waits for it
-- (M.originMoving, menuPause.waitFor) and the car is frozen instead, so it cannot roll meanwhile. Only where that
-- pause is taken off: a stage loaded at the ATC's board behind the time control card (run.checkInNow, held from the
-- start of its travel), or any other load under a loading screen (M.loadingUp, set by main.lua). Never on Route to
-- start or a stage loaded as the car drives up: that car is the player's to drive.
M.loadingUp = function() return false end
local function holdForMove(on)
  if on then
    if run.moveHeld then return end
    local _, veh = carPos()
    if veh and speed() < M.STOPPED_MS then
      freeze(veh, true)
      run.moveHeld = veh
    end
  elseif run.moveHeld then
    freeze(run.moveHeld, false)
    run.moveHeld = nil
  end
end
local function holdsForMove()
  if run.checkInNow then return true end
  local ok, up = pcall(M.loadingUp)
  return ok and up == true
end

-- The world's origin on its way to the stage: the run in its anchor step (or just before it, a car not teleported:
-- travel lasts a frame there). main.lua keeps the loading screen's pause off until it is over, and the screen shows it.
function M.originMoving()
  if not run then return false end
  return run.state == 'anchor' or (run.state == 'travel' and not run.teleported)
end

-- (#63) BeamNG.Earth's anchor request, for the log: 'purpose at lat, lon', or 'none'.
local function pendingText(es)
  local p = es and es.pending
  if not p then return 'none' end
  return string.format('%s at %s, %s', tostring(p.purpose), p.lat and string.format('%.5f', p.lat) or '?',
    p.lon and string.format('%.5f', p.lon) or '?')
end

local function stepTravel(dt)
  -- (checked in at the board, or any load under a loading screen, whose pause is off from here (menuPause.waitFor):
  -- held until the origin move is over; tried each frame, as a car still creeping is frozen only once stopped)
  if not run.teleported and holdsForMove() then holdForMove(true) end
  run.t = run.t + dt
  if run.teleported and run.t < 2 then return end
  if not earth.ready() then
    run.readyFor = 0
    if run.t > 180 then fail('the world did not load at the start') end
    return
  end
  run.readyFor = (run.readyFor or 0) + dt
  if run.teleported and run.readyFor < M.TELEPORT_SETTLE_S then return end
  setState('anchor')
  local c = run.stage.centre
  local la, lo = earth.anchor()
  if not c or (la and geo.metres(la, lo, c.lat, c.lon) <= M.ANCHOR_CLOSE_M) then
    run.checks.originMoved = 'not needed'
    holdForMove(false)
    setState('build')
    return
  end
  local es = earth.anchorState()
  local ok, why = earth.moveOriginTo(c.lat, c.lon)
  run.anchorAsked = ok
  if not ok then
    run.checks.originMoved = 'refused: ' .. tostring(why)
    log('W', logTag, 'origin not moved to the stage centre: ' .. tostring(why))
    holdForMove(false)
    setState('build')
  else
    -- (the anchor it had when asked: any commit after it ends the wait, wherever it landed -- stepAnchor)
    run.anchorFrom = es and { id = es.id } or nil
    run.anchorPending = nil
    log('I', logTag, string.format('origin move: asked for %.5f, %.5f (the anchor now %s, #%s; %s pending before)',
      c.lat, c.lon, la and string.format('%.5f, %.5f', la, lo) or '?', tostring(es and es.id), pendingText(es)))
    if holdsForMove() then holdForMove(true) end
  end
end

-- (#63) Done once BeamNG.Earth has nothing pending and is not rebasing, and either its anchor is at the stage (the
-- old test) or it has committed any anchor since we asked. The third drive showed why the second: our request is a
-- 'resync', and BeamNG.Earth re-asks a stale resync at its OLD anchor (core.lua, "the player may have driven off the
-- terrain the server prepared"), so the commit can land at the old place and the 500 m test never passed; the 25 s
-- give-up then came first and that pending request committed later, mid-stage, shifting the world under the notes.
-- So while a request of its own is still pending the wait goes on (ANCHOR_PENDING_MAX_S), and only with nothing
-- pending does ANCHOR_WAIT_S give up.
M.ANCHOR_PENDING_MAX_S = 90
local function stepAnchor(dt)
  run.t = run.t + dt
  local c = run.stage.centre
  local la, lo = earth.anchor()
  local es = earth.anchorState()
  if es then
    local pk = pendingText(es)
    if pk ~= run.anchorPending then
      run.anchorPending = pk
      log('I', logTag, string.format('origin move: BeamNG.Earth\'s anchor request now %s (%.1f s)', pk, run.t))
    end
  end
  local busy = es ~= nil and (es.pending ~= nil or es.rebasing)
  local close = la and geo.metres(la, lo, c.lat, c.lon) <= M.ANCHOR_CLOSE_M
  local committed = es ~= nil and run.anchorFrom ~= nil and es.id ~= nil and es.id ~= run.anchorFrom.id
  if not busy and (close or committed) and not earth.rebasing() and earth.ready() then
    local off = la and geo.metres(la, lo, c.lat, c.lon) or nil
    run.checks.originMoved = close and 'yes' or string.format('landed %.0f m from the stage centre', off or -1)
    log('I', logTag, string.format('origin move: committed, anchor #%s at %s after %.1f s (%s m from the stage centre)',
      tostring(es and es.id), la and string.format('%.5f, %.5f', la, lo) or '?', run.t,
      off and string.format('%.0f', off) or '?'))
    earth.originMoved()
    -- (not on a car loaded round as it drove up, Route to start: the reset snaps the camera twice at speed, and
    --  BeamNG.Earth's camshift carries the camera across the move)
    if not run.droveIn then M.resetCameraSoon() end
    holdForMove(false)
    setState('build')
  elseif (run.t > M.ANCHOR_WAIT_S and not busy) or run.t > M.ANCHOR_PENDING_MAX_S then
    holdForMove(false)
    earth.originMoved()
    run.checks.originMoved = 'timed out'
    local why = busy and 'BeamNG.Earth still busy' or (committed and 'committed, the world not ready')
      or 'nothing pending, no commit seen'
    log('W', logTag, string.format('origin move: stopped waiting after %.1f s (%s; request %s, anchor #%s): the world '
      .. 'may shift during the run', run.t, why,
      pendingText(es), tostring(es and es.id)))
    setState('build')
  end
end

-- A bridge's far end on the line (its distance along), or nil: looked for only on the stretch from the bridge's start
-- s to BRIDGE_MAX_M past it -- a stage that comes back over the same ground later must not take its far end from that
-- later pass -- and kept only when it is within LANDMARK_OFF_M of the line, past s and no more than BRIDGE_MAX_M on.
-- p: the far end in game coordinates { x, y }.
M.BRIDGE_MAX_M = 300
function M.bridgeEnd(line, cum, s, p)
  if not (line and cum and s and p) or #line < 2 then return nil end
  local lo = geo.segAt(cum, s)
  local hi = geo.segAt(cum, s + M.BRIDGE_MAX_M)
  local _, _, s2, off2 = geo.locate(line, cum, p, lo, hi)
  if not (s2 and off2) or off2 > M.LANDMARK_OFF_M then return nil end
  if s2 <= s or s2 - s > M.BRIDGE_MAX_M then return nil end
  return s2
end

local buildNotes     -- (below)
-- The stage's notebook built from run.line (game coordinates now) and run.buildIn.
local function buildFromIn(b)
  b = b or run.buildIn
  return writer.build(run.line, { startM = run.startM, finishM = run.finishM, name = run.stage.name,
    mute = b.mute, landmarks = b.landmarks, speaks = b.speaks, ladder = b.ladder,
    -- (#47: the notes on past the finish to the stop control)
    stop = run.stopCtl and (function() local x, y = earth.toGame(run.stopCtl.lat, run.stopCtl.lon, 0)
      return x and { x = x, y = y } or nil end)() or nil,
    quatFn = function(x, y, z) local q = quatFromDir(vec3(x, y, z), vec3(0, 0, 1)) return q.x, q.y, q.z, q.w end })
end

-- (#65) The co-driver's notes put down again after a world shift: their positions are game coordinates of the frame
-- they were loaded in, so after BeamNG.Earth moves the origin the co-driver waits for the car where the notes no
-- longer are and goes quiet. Built again from the line (which project() has moved into the new frame, as the HUD's
-- progress and the props are) and loaded in place of the old ones, picked up from where the car is.
local function rebuildNotes()
  run.notesStale = nil
  local okB, built = pcall(buildFromIn)
  if not okB then
    log('E', logTag, 'co-driver: could not rebuild the notes after the world shift: ' .. tostring(built))
    return
  end
  local okW, werr = pcall(writer.write, run.dir, built)
  if not okW then log('E', logTag, 'co-driver: could not write the rebuilt notes: ' .. tostring(werr)) return end
  run.built = built
  local ok, why = rallyA.reload(run.id, run.dir, built.openingM)
  run.checks.notesRebuilt = (run.checks.notesRebuilt or 0) + (ok and 1 or 0)
  log(ok and 'I' or 'E', logTag, 'co-driver: notes rebuilt after the world shift' .. (ok and '' or (': ' .. tostring(why))))
end

local function stepBuild()
  if run.oldRebase then earth.setRebaseDistance(M.MAX_REBASE_M) end
  -- (a live run with nothing matched yet: its line's height from the car, now it is at the stage)
  local lr = run.live
  if lr and lr.version == 0 then
    local okP, pose = pcall(earth.pose)
    local alt = okP and type(pose) == 'table' and tonumber(pose.alt) or nil
    if alt then
      liveRecce.setBaseAlt(lr, alt)
      events.setLive(run.event.id, run.stage.id, lr.source)
      local latlon, sF, fF = stageLatLon(run.stage, lr.source)
      run.latlon, run.startFlat, run.finishFlat = latlon, sF, fF
    end
  end
  if not project() then fail('could not put the stage into game coordinates') return end
  if not buildNotes() then return end
  rallyA.notesOn(false)        -- (no calls on the way to the start: on at GO)
  setState('place')
end

-- The stage's notes built from run.line (in game coordinates: project) and loaded into the rally engine: at the
-- build, and again each time a live recce has read further (takeLive). false when the run failed.
buildNotes = function(soft)
  -- (no notes on the stretches of a matched line with no road on the map: its hand-drawn corners are not the road's)
  local mute, from = {}, nil
  for i, p in ipairs(run.line) do
    if p.gap then from = from or run.cum[i]
    elseif from then mute[#mute + 1] = { from - M.MUTE_PAD_M, run.cum[i] + M.MUTE_PAD_M } from = nil end
  end
  if from then mute[#mute + 1] = { from - M.MUTE_PAD_M, run.cum[#run.cum] } end
  run.mute = mute
  -- (the same stretches unpadded, for the HUD's flag (hudFrame.recceFlag): not a live line's part not read yet
  --  (liveRecce.stitch: unread), which is not road missing from the map)
  local gaps, gFrom = {}, nil
  for i, p in ipairs(run.line) do
    if p.gap and not p.unread then gFrom = gFrom or run.cum[i]
    elseif gFrom then gaps[#gaps + 1] = { gFrom, run.cum[i] } gFrom = nil end
  end
  -- (the first point not read yet: a stretch that runs into it has no known end; the HUD flags the car closing on it)
  run.unreadM = nil
  for i, p in ipairs(run.line) do if p.unread then run.unreadM = run.cum[i] break end end
  if gFrom then gaps[#gaps + 1] = { gFrom, run.cum[#run.cum] } end
  if run.unreadM then
    local last = gaps[#gaps]
    if last and math.abs(last[2] - run.unreadM) < 1 then last[3] = 'open' end
  -- (a recce that stops short of the flying finish: no notes from its end on)
  elseif run.checks.line == 'recce' and run.lineEndM and run.finishM
      and run.finishM - run.lineEndM >= events.RECCE_SHORT_OF_FF_M then
    gaps[#gaps + 1] = { run.lineEndM, run.finishM, 'short' }
  end
  -- (a stretch ahead of the car that the last line did not have: flagged at once, however far ahead it is. Known by
  --  its start: a stretch running into the part not read yet grows at its end as more is read)
  local along = run.along or run.startM or 0
  for _, g in ipairs(gaps) do
    local known = false
    for _, o in ipairs(run.gaps or {}) do
      if math.abs(o[1] - g[1]) < 50 then known = true break end
    end
    if not known and g[2] > along and run.gaps then run.gapFound, run.gapFoundAt = g, run.realT or 0 break end
  end
  run.gaps = gaps
  run.checks.notesMutedKm = 0
  for _, r in ipairs(mute) do run.checks.notesMutedKm = run.checks.notesMutedKm + (r[2] - r[1]) / 1000 end
  -- junctions and bridges (from the matched line's map data) found on the line the stage runs on
  -- (each in order along the line, the junctions and the bridges each a list of their own as the file keeps them, so
  -- a junction the stage goes through twice is called on each pass: junctions.placeInOrder)
  local lms = {}
  local lists = { {}, {} }
  for _, lm in ipairs(events.landmarks(run.event.id, run.stage.id, run.stage)) do
    local l = lists[lm.type == 'overBridge' and 2 or 1]
    l[#l + 1] = lm
  end
  for _, list in ipairs(lists) do
    local pts = {}
    for k, lm in ipairs(list) do
      local x, y = earth.toGame(lm.lat, lm.lon, 0)
      pts[k] = x and { x = x, y = y } or false
    end
    local at = junctions.placeInOrder(run.line, run.cum, pts, M.LANDMARK_OFF_M)
    for k, lm in ipairs(list) do
      -- (F52: the junction a stage starts off, behind its start board, is taped but not called)
      if at[k] and (lm.type == 'overBridge' or at[k].along >= run.startM) then
        local item = { s = at[k].along, type = lm.type }
        -- (a bridge's far end: the stretch whose heights are the valley's; on the line after its start)
        local ex, ey = nil, nil
        if lm.endLat and lm.endLon then ex, ey = earth.toGame(lm.endLat, lm.endLon, 0) end
        if ex then item.sEnd = M.bridgeEnd(run.line, run.cum, item.s, { x = ex, y = ey }) end
        lms[#lms + 1] = item
      end
    end
  end
  table.sort(lms, function(a, b) return a.s < b.s end)
  -- (only the calls the player's voice can say: rallyAdapter.speaks)
  local okS, speaks, style, ladder = pcall(rallyA.speaks)
  if not okS then speaks, style, ladder = nil, nil, nil end
  run.checks.voiceStyle = style or 'not known (every call written)'
  -- (kept for a rebuild after a world shift, #65: the voice is locked for the run, and these are distances along)
  -- (kept only once the build took: a live recce's line that fails to build leaves the run on its old line, and a
  --  rebuild after a world shift must use that line's inputs, not the failed one's)
  local buildIn = { mute = mute, landmarks = lms, speaks = speaks, ladder = ladder }
  local okB, built = pcall(buildFromIn, buildIn)
  if okB then run.buildIn = buildIn end
  if not okB then
    -- (a live recce's later line: the run goes on with the notes it has)
    if soft then log('E', logTag, 'live recce: the notes could not be built again: ' .. tostring(built)) return false end
    fail('could not build the stage: ' .. tostring(built))
    return false
  end
  writer.write(run.dir, built)
  run.built = built
  local ok, why = rallyA.load(run.id, run.dir)
  if ok then rallyA.setOpening(built.openingM) end   -- (the first call says how far its corner is)
  run.checks.rallyEngine = ok and 'loaded' or ('failed: ' .. tostring(why))
  run.checks.cornersFound = built.corners
  run.checks.notesWritten = built.notes
  run.checks.junctionsBridges = built.landmarks
  -- (what the notes call, as one line for the developer panel and the results file: "crest 12, hairpin 3, ...")
  local names = {}
  for t in pairs(built.calls or {}) do if t ~= 'corner' then names[#names + 1] = t end end
  table.sort(names)
  for i, t in ipairs(names) do names[i] = t .. ' ' .. built.calls[t] end
  run.checks.calls = table.concat(names, ', ')
  if not ok then
    log('E', logTag, 'rally engine: ' .. tostring(why) .. ' (the run goes on without a co-driver)')
  else
    local st = rallyA.status()
    run.checks.notesLoaded = st and st.notes or 0
    local worst, lowest = rallyA.heightCheck(built.nodes)
    run.checks.heightKeptM = worst
    run.checks.lowestDrivelineZ = lowest
    -- (the corners' grades as the game measures them, against ours: a game update that measures differently would
    --  have every corner called a grade out. In the log only, until it has been checked in game)
    local okG, gc = pcall(rallyA.gradeCheck)
    if okG and gc then
      run.checks.gradeCheck = string.format('%d of %d', gc.same, gc.checked)
      log(gc.mismatch and 'W' or 'I', logTag, string.format('co-driver: %d of %d corner grades match%s',
        gc.same, gc.checked, gc.mismatch and ' (this game version may measure corners differently)' or ''))
      for _, f in ipairs(gc.far or {}) do
        log('W', logTag, string.format('co-driver: note %d graded %d by the game, %d by us: called a grade out', f[1],
          f[3], f[2]))
      end
    end
  end
  return true
end

-- A live recce that has read further (liveRecce.update): the run takes its new line. Before the build, only the
-- lat / lon line (the build projects it); after, the line in game coordinates, the start and finish on it, the car's
-- place along it, the notes built again and given to the rally engine (on again from where the car is, once the
-- stage is under way), and the dressing planned again when the line has grown by DRESS_AGAIN_M or is whole.
local setupDressing   -- (below)
M.LIVE_HOLD_BEFORE_GO_S = 35  -- no new line given this close to GO (the 30 s call and the countdown) ...
M.LIVE_HOLD_AFTER_GO_S = 5    -- ... nor this soon after it (the engine's first note, as the car pulls away)
M.LIVE_TRIES = 3              -- a new line that cannot be taken: tried this many times, then the next one waited for
M.LIVE_AFTER_FINISH_S = 60    -- the live recce read on this long after the finish, for the whole line to be saved
M.FINISH_MOVED_M = 2          -- the flying finish's boards set again when a new line moves it this far
M.LIVE_NO_ROADS_S = 45        -- no road graph round the car this long into a live run: the player is told
M.LIVE_FOLLOW_M = 600          -- the car looked for this far either way of where it was, on the new line
M.DRESS_AGAIN_M = 1000
local function takeLive()
  local lr = run.live
  local src = lr.source
  local s = run.state
  -- (after the finish: the line is saved for the next run, and nothing more is given to this one)
  if s == 'finished' then return true end
  events.setLive(run.event.id, run.stage.id, src)
  local latlon, startFlat, finishFlat = stageLatLon(run.stage, src)
  local flatLen = 0
  for i = 2, #latlon do flatLen = flatLen + geo.metres(latlon[i - 1][1], latlon[i - 1][2], latlon[i][1], latlon[i][2]) end
  -- (everything the swap changes, kept to be put back if it cannot be made)
  local keys = { 'latlon', 'latlonLength', 'startFlat', 'finishFlat', 'line', 'cum', 'startM', 'finishM', 'finishInGap',
    'prevAlong', 'along', 'mute', 'lineKey', 'lineStart', 'lineFinish', 'gaps', 'gapFound', 'gapFoundAt', 'unreadM', 'lineEndM' }
  local was = {}
  for _, k in ipairs(keys) do was[k] = run[k] end
  local wasChecks = { line = run.checks.line, notesMutedKm = run.checks.notesMutedKm }
  local function back()
    for _, k in ipairs(keys) do run[k] = was[k] end
    run.checks.line, run.checks.notesMutedKm = wasChecks.line, wasChecks.notesMutedKm
  end
  run.latlon, run.latlonLength, run.startFlat, run.finishFlat = latlon, flatLen, startFlat, finishFlat
  -- (the time is kept against the whole line once there is one: the saved line the next run is timed on)
  if lr.final then
    run.lineKey = events.lineKey(src, 'matched')
    local span = events.timedSpan(src, run.stage)
    run.lineStart, run.lineFinish = span and span.start, span and span.finish
    run.checks.line = 'live (whole line by ' .. string.format('%.0f m', (run.along or 0) - (run.startM or 0)) .. ')'
  end
  if s == 'travel' or s == 'anchor' or s == 'build' or not run.line then return true end
  if earth.rebasing() then back() return false end            -- (the origin is moving: next frame)
  local oldFF = geo.pointAt(run.line, run.cum, run.finishM)
  if not project() then
    back()
    log('W', logTag, 'live recce: the new line could not be put into game coordinates')
    return false
  end
  local p = carPos()
  if p and run.prevAlong then
    local along = geo.follow(run.line, run.cum, p, run.prevAlong, M.LIVE_FOLLOW_M, M.LIVE_FOLLOW_M, M.OFF_ROUTE_M)
    run.prevAlong = along
    run.along = along
  end
  local t0 = os.clock()
  local notesWere = s == 'running' or (s == 'toStop')
  if not buildNotes(true) then
    -- (the old line kept; its notes are still the rally engine's, as buildNotes failed before loading any)
    back()
    return false
  end
  rallyA.notesOn(notesWere)
  rallyA.resync()              -- (the reloaded co-driver set to where the car is)
  -- (the flying finish and the stop control set again where the finish moved; the start's tree and boards are left
  --  where they stand: the car is at them or past them)
  local newFF = geo.pointAt(run.line, run.cum, run.finishM)
  if oldFF and newFF and ((oldFF.x - newFF.x) ^ 2 + (oldFF.y - newFF.y) ^ 2) > M.FINISH_MOVED_M ^ 2 then
    pcall(M.resetFinishSites)
  end
  run.checks.liveSwaps = (run.checks.liveSwaps or 0) + 1
  log('I', logTag, string.format('live recce: notes to %.0f m of %.0f m (%d notes; match %.0f ms, notes %.0f ms; car at %.0f m)',
    src.reachM or 0, lr.total, run.built and run.built.notes or 0, lr.matchMs or 0, (os.clock() - t0) * 1000, run.along or 0))
  if run.dress ~= nil and (lr.final or (src.reachM or 0) - (run.dressedAtM or 0) >= M.DRESS_AGAIN_M) then
    run.dressedAtM = src.reachM or 0
    local okD, whyD = pcall(setupDressing)
    if not okD then log('W', logTag, 'stage dressing: not put out again (' .. tostring(whyD) .. ')') end
  end
  return true
end

-- Not now: the countdown's last LIVE_HOLD_BEFORE_GO_S and the first LIVE_HOLD_AFTER_GO_S of the stage, while the
-- rally engine holds the countdown lines and plays its first note (a reload would drop them).
local function liveHeld()
  local s = run.state
  if s == 'waitStart' and run.startAt and run.startAt - M.clock() < M.LIVE_HOLD_BEFORE_GO_S then return true end
  if s == 'running' and (run.clock or 0) < M.LIVE_HOLD_AFTER_GO_S then return true end
  return false
end

local function liveTick()
  local lr = run.live
  if not lr then return end
  local okU, fresh = pcall(liveRecce.update, lr)
  if not okU then log('W', logTag, 'live recce: ' .. tostring(fresh)) end
  if lr.final and not lr.saved then pcall(liveRecce.save, lr) end
  if lr.final and run.onlineWait then pcall(M.onlineLine) end
  -- (no road graph round the car at all a while into the run: BeamNG.Earth's roads or traffic are off, and the
  --  co-driver would be silent with nothing said)
  -- (a flag on the HUD, hudFrame.recceFlag, held until a road graph comes)
  if lr.reads == 0 and not lr.final and not run.liveWarned and (run.realT or 0) > M.LIVE_NO_ROADS_S then
    run.liveWarned, run.noRoads = true, true
    log('W', logTag, 'live recce: no road graph round the car in ' .. M.LIVE_NO_ROADS_S .. ' s')
    -- (before GO the flag may not be up yet (under the start line's timecard): said now, while there is time to
    --  turn them on)
    if run.state ~= 'running' and not (run.state == 'waitStart' and run.startAt
        and run.startAt - M.clock() <= hudFrame.TIMECARD_UNTIL_S) then
      say('No pacenotes: turn on BeamNG.Earth\'s roads and traffic.', 8, 'warning', run.stage.name)
    end
  end
  if run.noRoads and (lr.reads > 0 or lr.final) then run.noRoads = nil end
  if lr.version ~= run.liveSeen and not liveHeld() then
    local okT, took = pcall(takeLive)
    if not okT then log('E', logTag, 'live recce: the new line was not taken: ' .. tostring(took)) end
    -- (taken, or given up on after LIVE_TRIES for this version: the next one tries again)
    if okT and took then run.liveSeen, run.liveTries = lr.version, 0
    else
      run.liveTries = (run.liveTries or 0) + 1
      if run.liveTries >= M.LIVE_TRIES then run.liveSeen, run.liveTries = lr.version, 0 end
    end
  end
end

-- The car's progress along the stage line: followed from where it was, so it never jumps to another part of the
-- stage that passes close by (geo.follow).
local function progress(p)
  local along, off = geo.follow(run.line, run.cum, p, run.prevAlong, M.FOLLOW_BACK_M, M.FOLLOW_AHEAD_M, M.OFF_ROUTE_M)
  run.prevAlong = along
  return along, off
end

-- The game's start clock fed as its own rally modes feed it (gameplay_rallyStartClock.onRallyDataUpdated): the rally
-- clock, the seconds to the start, and 'countdown' while the car waits on the line (its picture-in-picture view).
M.CLOCK_EXT = 'gameplay_rallyStartClock'
M.START_CLOCK_FEED_S = 0.5      -- (after GO: the start clock fed this often, J65)
local function feedStartClock()
  if not (run and run.clockBase and extensions and extensions.hook and rawget(_G, M.CLOCK_EXT)) then return end
  local now = M.clock()
  local s = run.state
  local data = { rallyClock = { wallClockSecs = now % 86400 } }
  -- (the view shows only while the state is 'countdown': setting clockView 'off' never says so; the LED board on the
  -- start tree still counts down from countdownData)
  if s == 'waitStart' and settings.get('clockView') ~= 'off' then data.activeState = 'countdown'
  elseif s == 'running' then data.activeState = 'stageActive'
  else data.activeState = 'vehicleProximity' end
  if run.startAt then
    local left = run.startAt - now
    data.countdownData = left > 0 and s ~= 'running' and { timeUntilLaunch = left, state = 'countdown' }
      or { timeUntilLaunch = 0, state = 'launched' }
  end
  pcall(extensions.hook, 'onRallyDataUpdated', data)
end
M._feedStartClock = feedStartClock
local function startClockOff()
  if run and run.clockExtOwned and extensions and extensions.unload then pcall(extensions.unload, M.CLOCK_EXT) end
  if run then run.clockExtOwned = nil end
end

-- The start clock's picture-in-picture in the top right corner of the screen (the game puts it at the top in the
-- middle, in the driver's view; above the speedometers, as in 1.1.0, the boost gauge covered it). The game's extension sets its place every frame from fixed values; this moves
-- it after that, in onDrawDebug (main.lua): the last hook before the frame is drawn. Its size stays the game's.
M.CLOCK_VIEW_NAME = 'rallyStartClockView'
M.CLOCK_VIEW_RIGHT = 0.015      -- (gap to the screen's right edge, share of its width)
M.CLOCK_VIEW_CENTRE_Y = 0.5     -- (the view's middle this far down the screen, share of its height). It sat 3 %
                                -- from the top until 1.2.5, where the game's own messages and toasts appear and it
                                -- was in their way (the user, 2026-11-13). Halfway down the right edge clears both
                                -- those and the boost gauge that covered it when 1.1.0 put it above the speedometers.
function M.placeClockView()
  if not (run and rawget(_G, M.CLOCK_EXT)) then return end     -- (only in our runs: the game's rally mode keeps its own)
  if settings.get('clockView') ~= 'right' then return end       -- ('top': where the game puts it; 'off': not shown)
  local rvm = rawget(_G, 'RenderViewManagerInstance')
  if not (rvm and rvm.getView) then return end
  local ok, view = pcall(rvm.getView, rvm, M.CLOCK_VIEW_NAME)
  if not (ok and view and view.active) then return end
  local canvas = scenetree.findObject and scenetree.findObject('Canvas')
  if not (canvas and canvas.getWindowClientSizeXY) then return end
  local W, H = canvas:getWindowClientSizeXY()
  local res = view.resolution
  local w, h = res and res.x, res and res.y
  if not (W and H and w and h and w > 1 and h > 1) then return end
  local x = math.floor(W - w - W * M.CLOCK_VIEW_RIGHT + 0.5)
  local y = math.floor(H * M.CLOCK_VIEW_CENTRE_Y - h / 2 + 0.5)
  view.compositeRect = RectI(math.max(0, x), math.max(0, y), w, h)
end

-- (a control's place in game coordinates now)
local function ctlGame(c)
  local x, y = earth.toGame(c.lat, c.lon, 0)
  return x and { x = x, y = y } or nil
end

-- The controls' boards and tents (props.lua), each facing the way the car comes through it.
-- (fwd m along the stage line from s0, in game coordinates now: run.line follows world shifts)
local function linePath(s0)
  return function(fwd)
    if not run or not run.line then return nil end
    local p, dir = geo.pointAt(run.line, run.cum, s0 + fwd)
    return { x = p.x, y = p.y, z = p.z, dx = dir.x, dy = dir.y }
  end
end

-- The stage dressing planned once, as the stage is set out: the matched file's junctions placed on the line the stage
-- runs on (as stepBuild places its landmarks), the corners the co-driver calls (for the spectator areas), and the
-- radio points by the rule. Only the file's junctions with their side roads (format 2, from the auto recce) get tape
-- and marshals; a format 1 file's junctions still get direction boards (from the line), and with no file the radio
-- points and spectator areas still go up (they need only the line and its corners). The log says why the junctions
-- have no tape -- and an old (format 1) auto recce line says so on screen too, once as the stage is set out: re-run
-- Auto recce (review round 2).
-- The organisers' points (events.marks: { kind, name, lat, lon }...) placed on a line in game coordinates -- the one
-- driven, a matched line or a recce, not the map's -- for dressing.plan: { { kind, name, along, offLineM }... } with
-- offLineM signed, + right of the driving direction, - left. Each located on its own (they need not be in order);
-- one more than MARKS_OFF_LINE_M off the line dropped. toGame(lat, lon, z) -> x, y.
M.MARKS_OFF_LINE_M = 100
local function marksOnLine(line, cum, marks, toGame)
  local out = {}
  if not line or #line < 2 then return out end
  for _, m in ipairs(marks or {}) do
    local x, y = toGame(m.lat, m.lon, 0)
    if x then
      local i, t, s, off = geo.locate(line, cum, { x = x, y = y })
      if off <= M.MARKS_OFF_LINE_M then
        local a, b = line[i], line[i + 1]
        local dx, dy = b.x - a.x, b.y - a.y
        local fx, fy = a.x + dx * t, a.y + dy * t
        -- (the right of the way (dx, dy) is (dy, -dx))
        local side = (x - fx) * dy - (y - fy) * dx
        out[#out + 1] = { kind = m.kind, name = m.name, along = s, offLineM = side < 0 and -off or off }
      end
    end
  end
  return out
end
M._marksOnLine = marksOnLine

setupDressing = function()
  if not M.DRESSING then
    run.checks.dressing = 'off (runner.DRESSING)'
    log('I', logTag, 'stage dressing: ' .. run.checks.dressing)
    return
  end
  local d = { known = {} }
  run.dress = d
  local fromFile = events.junctions(run.event.id, run.stage.id, run.stage)
  local js, withSides = {}, 0
  -- (each on its own pass of the line, in the file's order: junctions.placeInOrder)
  local pts = {}
  for k, j in ipairs(fromFile or {}) do
    local x, y = earth.toGame(j.lat, j.lon, 0)
    pts[k] = x and { x = x, y = y } or false
  end
  local at = junctions.placeInOrder(run.line, run.cum, pts, M.LANDMARK_OFF_M)
  for k, j in ipairs(fromFile or {}) do
    local x, y = pts[k] and pts[k].x, pts[k] and pts[k].y
    local s = at[k] and at[k].along
    if s then
      local c = {}
      for k, v in pairs(j) do c[k] = v end
      c.along, c.x, c.y = s, x, y
      js[#js + 1] = c
      if type(j.sides) == 'table' then withSides = withSides + 1 end
      d.known[#d.known + 1] = { along = s, file = j }
    end
  end
  local m = (run.live and run.live.source) or (events.matched and events.matched(run.event.id, run.stage.id))
  -- (the file's own junctions with side roads, placed on the line or not)
  local fileSides = 0
  for _, j in ipairs(fromFile or {}) do if type(j.sides) == 'table' then fileSides = fileSides + 1 end end
  if not fromFile then
    log('I', logTag, 'stage dressing: no matched line for this stage: no junction dressing')
  elseif (type(m) == 'table' and m.format == 1) or (#fromFile > 0 and fileSides == 0) then
    log('I', logTag, 'stage dressing: no side roads for this stage (an old auto recce line): its junctions get '
      .. 'direction boards from the line, but no course tape and no marshals')
    -- (only on an old line still driven: one recced as it is driven gets its side roads, and is not told about it)
    if not run.live then say('Old auto recce line: no course tape or marshals', 6, 'info') end
  elseif #fromFile == 0 then
    log('I', logTag, 'stage dressing: no junctions in this stage\'s matched file: no junction dressing')
  elseif #js < #fromFile then
    log('I', logTag, string.format('stage dressing: %d of the file\'s %d junction(s) did not place on the driven line',
      #fromFile - #js, #fromFile))
  end
  -- the organisers' points the map marks on this stage, on the line actually driven
  local stored = events.marks(run.event.id, run.stage.id, run.stage)
  local marks = marksOnLine(run.line, run.cum, stored, earth.toGame)
  if #stored > 0 then
    log('I', logTag, string.format('stage dressing: %d of the map\'s %d point(s) on the driven line', #marks, #stored))
  end
  -- (the corners on run.line itself, from the start: not stageWriter.build's, whose line may have a lead-in added)
  local corners = writer.stageCorners(run.line, run.cum, { startM = run.startM, finishM = run.finishM, mute = run.mute })
  local sites = dressing.plan({ line = run.line, cum = run.cum, startM = run.startM, finishM = run.finishM,
    junctions = js, marks = marks, corners = corners, cornerStartM = run.startM, cornerStepM = writer.NOTE_STEP_M,
    atc = run.atc and ctlGame(run.atc), stop = run.stopCtl and ctlGame(run.stopCtl),   -- (#46: tape through the TC zones)
    seed = tostring(run.event.id) .. '/' .. tostring(run.stage.id),
    -- (the kinds the rally's map marks on any stage: none of those filled in by chance here)
    mapKinds = events.markedKinds and events.markedKinds(run.event.id, run.event) or nil })
  local n = props.setDressing(sites, earth.toGeo)
  run.checks.dressing = string.format('%d site(s), %d junction(s) from the file (%d with side roads)', n, #js,
    withSides)
  log('I', logTag, 'stage dressing: ' .. run.checks.dressing)
end

-- A developer's check of the dressing's models in the game (their turns were read from the mesh data, never seen):
-- one of each shape in a row dressing.SHOWCASE_AHEAD_M in front of the player's car, across the way it faces, each
-- turned as on a real stage driven towards them; the log says which is which, left to right. From the game's Lua
-- console: require('earthRally/runner').dressShowcase(), and .dressShowcaseClear() to take it away (a Lua reload
-- sweeps it too). docs/plan-1.6.0-stage-dressing.md, "Checking it in game". Returns the number of objects put down.
function M.dressShowcase()
  local veh = getPlayerVehicle and getPlayerVehicle(0)
  if not veh then log('W', logTag, 'dressing showcase: no car') return 0 end
  local p = veh:getPosition()
  local hx, hy = 0, 1
  if veh.getDirectionVector then
    local d = veh:getDirectionVector()
    if d and (d.x * d.x + d.y * d.y) > 1e-6 then hx, hy = d.x, d.y end
  end
  local rows = dressing.showcase(p.x, p.y, p.z, hx, hy)
  local n = props.showcase(rows, p.z)
  log('I', logTag, string.format('dressing showcase: %d object(s) %.0f m ahead, left to right:', n,
    dressing.SHOWCASE_AHEAD_M))
  for _, r in ipairs(rows) do log('I', logTag, 'dressing showcase: ' .. r.label) end
  return n
end
function M.dressShowcaseClear() props.clearShowcase() end

local function setupProps()
  props.clear()
  local sdir, sp = aheadDir(run.line, run.cum, run.startM)
  local slat, slon = earth.toGeo(sp.x, sp.y, sp.z)
  props.setSite('start', slat, slon, sdir, sp.z, linePath(run.startM))
  local fdir, fp = aheadDir(run.line, run.cum, run.finishM)
  local flat, flon = earth.toGeo(fp.x, fp.y, fp.z)
  props.setSite('ff', flat, flon, fdir, fp.z, linePath(run.finishM))
  if run.atc then
    local a = ctlGame(run.atc)
    if a then
      local site = props.setSite('atc', run.atc.lat, run.atc.lon, { x = sp.x - a.x, y = sp.y - a.y })
      site.toward, site.away = { lat = slat, lon = slon }, nil      -- (its road's way: the one leading on to the start)
      site.road = events.controlOnRoad(run.event.id, run.stage.id, 'atc', run.atc)  -- (on its road: issue #5)
    end
  end
  if run.stopCtl then
    local b = ctlGame(run.stopCtl)
    if b then
      local site = props.setSite('stop', run.stopCtl.lat, run.stopCtl.lon, { x = b.x - fp.x, y = b.y - fp.y })
      site.toward, site.away = nil, { lat = flat, lon = flon }      -- (its road's way: the one leading on from the finish)
      site.road = events.controlOnRoad(run.event.id, run.stage.id, 'stop', run.stopCtl)  -- (on its road: issue #5)
    end
  end
  -- the stage dressing: never allowed to stop a stage starting
  local okD, whyD = pcall(setupDressing)
  if not okD then
    run.dress = nil
    run.checks.dressing = 'failed: ' .. tostring(whyD)
    log('W', logTag, 'stage dressing: not put out (' .. tostring(whyD) .. ')')
  end
end


-- The flying finish's and the stop control's sites set again from run.line (a live recce's new line moved the
-- finish along it).
function M.resetFinishSites()
  if not run or not run.line then return end
  local fdir, fp = aheadDir(run.line, run.cum, run.finishM)
  local flat, flon = earth.toGeo(fp.x, fp.y, fp.z)
  props.setSite('ff', flat, flon, fdir, fp.z, linePath(run.finishM))
  if run.stopCtl then
    local b = ctlGame(run.stopCtl)
    if b then
      local site = props.setSite('stop', run.stopCtl.lat, run.stopCtl.lon, { x = b.x - fp.x, y = b.y - fp.y })
      site.toward, site.away = nil, { lat = flat, lon = flon }
      site.road = events.controlOnRoad(run.event.id, run.stage.id, 'stop', run.stopCtl)
    end
  end
end

-- A place for the car on the road near (x, y), the way dir (game coordinates), fwd m along the road from there (back
-- for fwd < 0): the road map's road (props.roadAt: the one best aligned with dir, within props.SNAP_M) walked along
-- its bends; with no road on the map there, straight along dir. Returns { x, y, z (or nil), dx, dy, road }.
function M.roadSpot(x, y, dir, fwd, toward)
  fwd = fwd or 0
  local e = props.orient(props.roadAt(x, y, dir), toward)
  if e then
    local w = fwd ~= 0 and props.walkRoad(e, fwd) or e
    return { x = w.x, y = w.y, z = w.z, dx = w.dx, dy = w.dy, road = true }
  end
  local l = math.sqrt(dir.x * dir.x + dir.y * dir.y)
  if l < 1e-6 then dir, l = { x = 0, y = 1 }, 1 end
  return { x = x + dir.x / l * fwd, y = y + dir.y / l * fwd, dx = dir.x / l, dy = dir.y / l, road = false }
end

-- The ground near the car (the ATC's spot has no height of its own): a ray down, trees above it left out.
local function groundNear(x, y, z0)
  local ray = rawget(_G, 'castRayStatic')
  if ray then
    for _, t in ipairs({ { 8, 40 }, { 25, 80 } }) do
      local top = z0 + t[1]
      local d = ray(vec3(x, y, top), vec3(0, 0, -1), t[2])
      if d and d < t[2] and math.abs(top - d - z0) <= t[1] + 2 then return top - d, true end
    end
  end
  return z0, ray and false or nil      -- (false: looked and found no ground near z0; nil: no ray to look with)
end
M.groundNear = groundNear     -- (the self-test puts the car down with it)


-- The game's traffic and parked cars out of the way for the stage: their systems' active amounts set to 0 (the cars
-- pooled away, out of sight), as BeamNG.Earth itself does over a teleport (navgraph.lua / parking.lua onTeleport), and
-- the player's amounts back at the tidy-up. BeamNG.Earth's adaptive traffic reads a 0 set by someone else as traffic
-- off and leaves it alone until the amount changes again. (Not the missions' freezeState: on BeamNG.Earth it drops the
-- parking system's sites, which only BeamNG.Earth sets, so the parked cars came back unmanaged: review 2026-11-12.)
local function systems()
  local gt, gp = rawget(_G, 'gameplay_traffic'), rawget(_G, 'gameplay_parking')
  local out = {}
  if gt and gt.setActiveAmount and gt.getTrafficVars and gt.getState and gt.getState() == 'on' then
    out.traffic = { set = gt.setActiveAmount, get = function() return (gt.getTrafficVars() or {}).activeAmount end }
  end
  if gp and gp.setActiveAmount and gp.getParkingVars and gp.getState and gp.getState() then
    out.parking = { set = gp.setActiveAmount, get = function() return (gp.getParkingVars() or {}).activeAmount end }
  end
  return out
end

-- Held, not set once: each TRAFFIC_HOLD_S until the tidy-up, any system showing cars again is set back to 0. BeamNG.Earth
-- holds its parked cars at 0 over a teleport and puts its amount back once the place is built, and starts its parking
-- only once it knows the place's driveways: at the check-in either can still be to come, and the parked cars came back
-- at Maryhill's start (in game, 2026-11-13). The first amount seen that is not 0 is the player's, given back after.
-- (shared with the full rally's Traffic Off, rallyRun: one hold-and-give-back) Each system (only: a set of names,
-- nil for all) showing cars set to 0, the first amount seen that is not 0 kept in stash[name]. Returns true when an
-- amount was kept this time.
local function holdAt0(stash, only, what)
  local kept = false
  for name, s in pairs(systems()) do
    if not only or only[name] then
      local ok, cur = pcall(s.get)
      -- (0 now: none showing, or BeamNG.Earth holding them over a teleport: looked at again next time)
      if ok and cur ~= nil and cur ~= 0 then
        if pcall(s.set, 0) and stash[name] == nil then
          stash[name], kept = cur, true
          log('I', logTag, (name == 'parking' and 'parked cars' or 'traffic') .. ' ' .. (what or 'out of the way for the stage'))
        end
      end
    end
  end
  return kept
end

-- The amounts in stash given back, each only where it is still our 0: an amount the player or BeamNG.Earth changed
-- since is theirs.
local function giveBack(stash)
  local sys = systems()
  for name, amount in pairs(stash) do
    local s = sys[name]
    if s then
      local ok, cur = pcall(s.get)
      if ok and cur == 0 then pcall(s.set, amount) end
    end
  end
end
M.trafficHoldAt0, M.trafficGiveBack = holdAt0, giveBack

local function trafficHold()
  local stash = run and run.trafficStash
  if not stash then return end
  holdAt0(stash)
  run.checks.trafficHidden = (stash.traffic and 'traffic ' or '') .. (stash.parking and 'parked cars' or '')
end

local function trafficOff()
  if not run or run.trafficStash then return end
  run.trafficStash, run.trafficHoldT = {}, 0
  trafficHold()
end

local function trafficOn()
  local stash = run and run.trafficStash
  if not stash then return end
  run.trafficStash = nil
  giveBack(stash)
end
M._trafficOff = function() trafficOff() end

-- Pure: is the car stopped where the stage starts from? `placed` is true while it stands where the mod set it
-- down and has not been driven since.
--
-- The three terms are not interchangeable; each catches a car the others let through.
--   `along` holds back a car that is behind the line BY THE LINE -- the ordinary approach, and a hairpin's other
--           leg, which can be a few metres away in a straight line and fifty along the road.
--   `off`   holds back a car beside the line. Because geo.locate clamps to the line's ends, it is ALSO what holds
--           back a car standing before a line that begins at the start: `along` reads 0 there however far back
--           the car is, and `off` reads the real distance to the line's first point.
--   `placed` is the only one that catches a car the mod set down within `off` of that first point, which is what
--           happens where the line begins within START_ZONE_BEFORE_M of the start and the road back bends round
--           -- a start inside a hairpin. There `along` clamps to 0, `off` reads a metre or two, and before 1.3.2
--           the countdown began on the frame the car was set down (docs/notes-1.3.0.md #1).
function M.onStartLine(along, off, startM, placed)
  if placed then return false end
  return along >= startM - M.START_ZONE_BEFORE_M and along <= startM + 3 and off <= M.START_ZONE_OFF_M
end

-- The car `backM` before the start line, facing the stage (on the ground there: a ray down from the line's height).
--
-- Three ways back, in order, because a stage line does not always reach behind its own start: along the stage's
-- own line where there is line to back along; else back along the road map's road, which is what the ATC path
-- does and which follows the bends; else straight back along the stage's direction. A line that begins AT the
-- start is the common case, not the exception -- the recce driven on Maryhill began on the start line, and a
-- matched line is cut to the stage -- so the road walk is the one that usually runs.
--
-- Returns how far back it went, where (lat / lon, which survives the world moving its origin while the player
-- waits, as a game position would not), and which of the three ways it was.
local function toStartLine(veh, backM)
  backM = backM or M.CAR_BEHIND_LINE_M
  local dir, s = aheadDir(run.line, run.cum, run.startM)
  local pos, face, how
  if run.startM >= backM then
    local d2, s2 = aheadDir(run.line, run.cum, run.startM - backM)
    pos, face, how = { x = s2.x, y = s2.y, z = s2.z }, d2, 'along the line'
  else
    local spot = M.roadSpot(s.x, s.y, dir, -backM, { x = s.x + dir.x, y = s.y + dir.y })
    pos, face = { x = spot.x, y = spot.y, z = spot.z or s.z }, { x = spot.dx, y = spot.dy, z = 0 }
    how = spot.road and 'along the road map' or 'straight back'
  end
  local z, hit = groundNear(pos.x, pos.y, pos.z or s.z or 0)
  -- (a road-map height from before the world was built here is not the ground's: the line's own height instead)
  if hit == false and how == 'along the road map' then z = groundNear(s.x, s.y, s.z or 0) end
  pos.z = z + 1.0
  M.placeCar(veh, pos, face)
  local la, lo = earth.toGeo(pos.x, pos.y, pos.z)
  return backM, la and { lat = la, lon = lo } or nil, how
end

-- The car set down CAR_BEFORE_ATC_M before the ATC at game point `a`, on the road it is on (the road map's road
-- beside it, best aligned with the way on to the start point `sp`, walked back along its bends), facing along it;
-- never the organisers' point itself, which can be metres off the road. `pz` is a height to look for the ground near.
-- Returns the spot ({ x, y, z, dx, dy, road }) without moving anything.
local function spotBeforeAtc(a, sp, pz, backM)
  backM = backM or M.CAR_BEFORE_ATC_M
  local spot = M.roadSpot(a.x, a.y, { x = sp.x - a.x, y = sp.y - a.y }, -backM, sp)
  local z, hit = groundNear(spot.x, spot.y, spot.z or pz)
  -- (a road from the place before the teleport, its road map not yet rebuilt here: its height is not the ground's)
  if spot.road and hit == false then
    spot = M.roadSpot(a.x, a.y, { x = sp.x - a.x, y = sp.y - a.y }, 0, sp)
    spot.road = false
    z = groundNear(a.x, a.y, pz)
    spot.x, spot.y = a.x - spot.dx * backM, a.y - spot.dy * backM
  end
  spot.z = z + 1.0
  return spot
end

-- The car put on that spot. Returns how ('on the road map' / 'no road on the map there').
local function setDownBeforeAtc(veh, a, sp, pz)
  local spot = spotBeforeAtc(a, sp, pz)
  M.placeCar(veh, spot, { x = spot.dx, y = spot.dy, z = 0 })
  return spot.road and 'on the road map' or 'no road on the map there'
end

-- (Bug sweep A6, A8) Where along the ATC's own road the car `p` stands: that road (the road map's, as spotBeforeAtc
-- finds it, oriented the way on to the start point `sp`; straight towards `sp` with no road there) looked at every
-- ATC_ROAD_STEP_M from fromM to toM (negative: before the board). Returns how far along the nearest look within
-- START_ZONE_OFF_M of the car is, or nil when the car is not on that stretch.
M.ATC_ROAD_STEP_M = 5
local function onAtcRoad(a, sp, p, fromM, toM)
  local dir = { x = sp.x - a.x, y = sp.y - a.y }
  local l = math.sqrt(dir.x * dir.x + dir.y * dir.y)
  if l < 1e-6 then return nil end
  local e = props.orient(props.roadAt(a.x, a.y, dir), sp)
  local best, bestD2 = nil, M.START_ZONE_OFF_M ^ 2
  for f = fromM, toM, M.ATC_ROAD_STEP_M do
    local w
    if e then w = f ~= 0 and props.walkRoad(e, f) or e
    else w = { x = a.x + dir.x / l * f, y = a.y + dir.y / l * f } end
    local d2 = (w.x - p.x) ^ 2 + (w.y - p.y) ^ 2
    if d2 <= bestD2 then best, bestD2 = f, d2 end
  end
  return best
end

-- (Bug sweep A7) Where faceStage last put the car (lat / lon): a car still standing there was set down by the mod, not
-- driven there, so Run stage sets it down properly rather than keeping it (faceStage's 'turned only' leaves it on
-- the organisers' raw start, up to 60 m off the line). Taken by the next stepPlace.
M.STILL_PLACED_M = 5
local placedAt = nil
local function markPlaced(pos)
  local la, lo = earth.toGeo(pos.x, pos.y, pos.z or 0)
  placedAt = la and { lat = la, lon = lo } or nil
end
local function takePlaced()
  local m = placedAt
  placedAt = nil
  local ps = m and earth.pose()
  return (ps and ps.lat and geo.metres(ps.lat, ps.lon, m.lat, m.lon) <= M.STILL_PLACED_M) or false
end

-- A car the stage loaded round as it drove up (Route to start), found standing still: where (lat / lon), so a
-- control's zone is not offered until it has been driven MOVED_OFF_M from there -- a car that stopped by the board
-- or on the line while the stage was still loading is not checked in or counted down on the frame it is ready
-- (docs/notes-1.3.0.md #1). nil while it is moving: rolling in and stopping is the player's own check-in.
local function stillAt()
  local ps = earth.pose()
  if not (ps and ps.lat) or (ps.speed or 0) >= M.STOPPED_MS then return nil end
  return { lat = ps.lat, lon = ps.lon }
end

-- (D36) where faceAtcFrom last set the car down on a matched ATC road point too far from the board to count as on it:
-- { stageId, lat, lon }. A car still there is ours, not the player's, so Run stage sets it down before the board.
local atcRoadPlaced = nil
M._atcRoadPlaced = function(w) if w ~= nil then atcRoadPlaced = w ~= false and w or nil end return atcRoadPlaced end
local function placedOnAtcRoad(stage)
  local w = atcRoadPlaced
  atcRoadPlaced = nil
  if not (w and stage and w.stageId == stage.id) then return false end
  local ps = earth.pose()
  return ps ~= nil and type(ps.lat) == 'number' and geo.metres(ps.lat, ps.lon, w.lat, w.lon) <= M.MOVED_OFF_M
end

local function stepPlace()
  if run.inRally then
    -- (kept on for the whole rally pass: BeamNG.Earth may set the car down again, its fall guard, its floor check)
    if M.keepingDamage() and M.keepCaught() == 0 then
      log('W', logTag, 'rally: the car was set down without the damage wrapper seeing it: the damage may be gone')
    end
  else
    M.keepDamage(false)     -- (BeamNG.Earth has set the car down by now: its own resets are its own again)
  end
  local p, veh = carPos()
  if not veh then fail('no car') return end
  setupProps()
  local a = run.atc and ctlGame(run.atc)
  if a then
    -- 40 m before the ATC on the road it is on (the road map's road beside it, best aligned with the way on to the
    -- start, walked back along its bends), facing along it; never the organisers' point itself, which can be metres
    -- off the road
    local _, sp = aheadDir(run.line, run.cum, run.startM)
    local d2a = p and ((p.x - a.x) ^ 2 + (p.y - a.y) ^ 2)
    -- On the stage: within START_ZONE_OFF_M of the run's line anywhere along it (the line keeps at most
    -- LINE_BEFORE_START_M before the start, so that is from its first point on). Never "driven there", however near
    -- the board: a car there has gone by the ATC, and leaving it made the run's first act a missed time control
    -- (the user, 2026-11-14: Auto recce, Go to start or a stopped Recce left the car behind the start line, an ATC
    -- under NO_SET_DOWN_M before it, and Run stage skipped the ATC). Read along the road, so a hairpin after the
    -- start is still on the stage. Wider than stepToAtc's own missed-ATC test (from START_ZONE_BEFORE_M before the
    -- start, within 100 m of it): a car anywhere on the stage is past the ATC. The cost: a stage that shares its
    -- approach road, or loops back past its ATC, has a car parked on that shared road set down before the board.
    -- Not a straight-line "nearer the start than the ATC" test: that one let a car 30 m into a stage with an ATC
    -- 20 m before it through, and moved players parked on approach roads from the start's side.
    -- Where the ATC itself is ON the line (under 30 m before the start), only from past its zone: a car parked short
    -- of the board there is the player's, and is kept. Never later than the start zone (START_ZONE_BEFORE_M before
    -- the line), where stepToAtc counts the miss: an ATC under 12 m before the start would otherwise push it past
    -- cars on the line. An ATC before the line's first point reads as that point (along 0) and adds nothing; one
    -- more than CONTROL_RADIUS_M off the line adds nothing either.
    local _, _, along, off = geo.locate(run.line, run.cum, p)
    local from = 0
    local _, _, atcAlong, atcOff = geo.locate(run.line, run.cum, a)
    if atcAlong > 0 and atcOff <= M.CONTROL_RADIUS_M then
      from = math.min(atcAlong + M.CONTROL_RADIUS_M, run.startM - M.START_ZONE_BEFORE_M)
    end
    local past = along >= from and off <= M.START_ZONE_OFF_M
    -- (Bug sweep A8) On the ATC's own road, from NO_SET_DOWN_M before the board to short of the start zone, while
    -- the line's nearest point is out on the stage (past the start's zone): a stage that shares its approach road, or
    -- loops back by its ATC. The car is on the way in, not on the stage: not moved.
    local atcToStart = math.sqrt((sp.x - a.x) ^ 2 + (sp.y - a.y) ^ 2)
    local onRoad = onAtcRoad(a, sp, p, -M.NO_SET_DOWN_M, atcToStart * M.ROAD_FACTOR)
    if past and along > run.startM + M.CONTROL_RADIUS_M and onRoad and onRoad < atcToStart - M.START_ZONE_BEFORE_M then
      past = false
    end
    -- (loaded as the car drove up, Route to start: kept wherever it is short of the stage, the board included. Not
    --  DRIVEN_THERE_MIN_M: the car is the player's, not one set down there, and a car still rolling in is not
    --  stopped in the zone; one already stopped waits to be driven, stillAt)
    -- (A7: never where faceStage put it, that being the mod's spot and not the player's; but a stage loaded as the car
    --  came up, a rally's skipped transit among them, keeps the car where it came. D36: nor on the matched ATC road
    --  point faceAtcFrom left it on. Both read every time, so neither spot is left over for a later stage.)
    local placed = takePlaced()
    local onAtcRoadSpot = placedOnAtcRoad(run.stage)
    local near = p and not run.teleported and not past and not onAtcRoadSpot and (run.drivenIn ~= nil
      or (not placed and d2a <= M.NO_SET_DOWN_M ^ 2 and d2a > M.DRIVEN_THERE_MIN_M ^ 2))
    if near then
      -- (driven here, e.g. by Route to start: left where it is)
      run.checks.atcSetDown = 'driven there'
      -- (Bug sweep A6) kept on the ATC's road past its board, short of the start: it has gone by the ATC already, so
      -- driving on to the line is not a missed time control (stepToAtc), unless it comes back into the ATC's zone
      run.pastAtc = (onRoad and onRoad > M.CONTROL_RADIUS_M) or nil
      -- (stopped at the board when the stage loaded behind the time control card, #40: checked in where it stands)
      run.atcStill = run.drivenIn and not run.checkInNow and stillAt() or nil
    else
      run.checks.atcSetDown = setDownBeforeAtc(veh, a, sp, p.z)
    end
    setState('toAtc')
    -- (#64: a rally's stage loaded behind the time control card checks in where the car stands: no "drive to it")
    if not run.checkInNow then say('Drive to the time control and stop at its red board.', 6, 'info', run.stage.name) end
  else
    -- Full time controls on a stage whose map has no arrival control. Before 1.3.2 the car went 4 m behind the
    -- line -- inside the 12 m start zone -- so it was standing stopped in the zone on the first frame it was
    -- asked, the start was set 12 s later whatever the world was doing, and the drive up to the line never
    -- happened (the user, 2026-11-13: "it should spawn you behind the start line so you can wait for the game to
    -- load before you go"). It is the same defect DRIVEN_THERE_MIN_M was added for on the ATC path, in the
    -- sibling path that was never checked for it, so it gets the same two moves: set the car down OUTSIDE the
    -- zone, and do not take "stopped on the line" for a start until it has moved since being put there.
    local _, sp = aheadDir(run.line, run.cum, run.startM)
    local d2s = p and ((p.x - sp.x) ^ 2 + (p.y - sp.y) ^ 2)
    -- Past the start (on the stage, beyond the line, as stepToStart's "back up" test reads it): set down behind
    -- the line, not asked to reverse back down the stage -- a car that came along the stage road from beyond the
    -- start, Route to start on a stage with no ATC (the ATC path's `past`, with the line itself as the control).
    local along, off
    if p then _, _, along, off = geo.locate(run.line, run.cum, p) end
    local past = along and off and along > run.startM + 2 and off <= M.START_ZONE_OFF_M
    -- (driven here, e.g. by Route to start, and not parked on the line itself: left where the player chose)
    -- (loaded as the car drove up, Route to start: kept wherever it is short of the line)
    local placed = takePlaced()     -- (A7, as on the ATC path)
    if p and not run.teleported and not past and (run.drivenIn ~= nil
        or (not placed and d2s <= M.NO_SET_DOWN_M ^ 2 and d2s > M.DRIVEN_THERE_MIN_M ^ 2)) then
      run.checks.startSetDown = 'driven there'
      -- (driven in to a stage with no time control: the mini map until the start line; a car we set down at the line
      --  is there already)
      run.noAtcPath = true
      -- (stopped on the line while the stage loaded: not taken for a start until driven, as a car set down there)
      run.startPlaced = run.drivenIn and stillAt() or nil
    else
      local back, at, how = toStartLine(veh, M.CAR_BEFORE_START_M)
      run.checks.startSetDown = string.format('%.0f m before the line, %s', back, how)
      -- Where it was put, in lat / lon: the car must be seen away from here before "stopped on the line" is taken
      -- for a start. Only set when WE put the car there -- a car the player drove up and left is where they chose
      -- to be, and asking them to shuffle it before their own stage would start reads as a bug of its own.
      run.startPlaced = at
    end
    setState('toStart')
    say('Drive up to the start line when you are ready.', 7, 'info', run.stage.name)
  end
  rallyA.resync()
  layoutOn()
end

local resultsUpdate      -- (below)

speed = function()
  local p = earth.pose()
  return p and p.speed or 0
end

local function sound(ev)
  local eng = rawget(_G, 'Engine')
  if eng and eng.Audio and eng.Audio.playOnce then pcall(eng.Audio.playOnce, 'AudioGui', ev) end
end

-- The car's controls in a control zone and on the start line.
--
-- In a control zone (moving): the brake at least BRAKE_LEVEL through the vehicle controller's override
-- (electrics.values.brakeOverride: the player's own harder braking kept, their input handed back untouched when it is
-- cleared), let go as the car stops, before the arcade gearbox's "brake at a standstill selects reverse" can act.
--
-- On the start line, from stopping until GO: the game's freeze (as its own rally countdown holds a staged car,
-- gameplay/rally/.../stagedCountdownUtils): the car cannot move, the engine revs freely (the frozen gearbox lets the
-- clutch out, as the game's perfectLaunch does), and its brake output reads full, so the car's launch control (the
-- game's twoStepLaunch controller, switched on for the start) arms on the throttle. Both let go at GO. Not a brake
-- override there: on the arcade gearbox (the game's default) a held brake on a stopped car selects reverse and then
-- swaps brake and throttle, which drove the car backwards (review 2026-11-12).
--
-- Vehicle Lua (sent with queueLuaCommand; defined again with each command, so a changed mod is not left running its
-- old version in a car after Ctrl+L):
--   'zone'    the brake override at least `level`
--   'launch'  launch control on (its state before kept)
--   'off'     the override cleared, launch control as the player had it
-- (its two globals set with rawset / read with rawget: the vehicle's Lua logs a warning for each new global otherwise)
M.VEH_CTL = [[
rawset(_G, 'earthRally_ctl', function(mode, level)
  local ev = electrics.values
  local st = rawget(_G, 'earthRally_st')
  if mode == 'off' then
    ev.brakeOverride = nil
    if st and st.ts then
      for _, c in ipairs(st.ts) do if c.setTwoStep then pcall(c.setTwoStep, st.tsWas == true, true) end end
    end
    rawset(_G, 'earthRally_st', nil)
    return
  end
  if not st then st = {} rawset(_G, 'earthRally_st', st) end
  if mode == 'launch' then
    ev.brakeOverride = nil
    if not st.ts then
      local ok, ts = pcall(function() return controller.getControllersByType('twoStepLaunch') end)
      if ok and type(ts) == 'table' and ts[1] then
        st.ts, st.tsWas = ts, false
        local s = ts[1].getState and ts[1].getState() or {}
        for k, v in pairs(s) do if type(k) == 'string' and k:sub(-8) == '_enabled' then st.tsWas = v == true end end
        for _, c in ipairs(ts) do if c.setTwoStep then pcall(c.setTwoStep, true, true) end end
      end
    end
    return
  end
  ev.brakeOverride = math.max(input.brake or 0, level or 0)
end)
]]
-- (every car sent a control since the last 'off', so a car the player switched away from is let go too)
local ctlCars = {}           -- vehicle id (or the object) -> the vehicle
local function carKey(veh)
  local ok, id = pcall(function() return veh:getID() end)
  return ok and id or veh
end
local function vehCtl(veh, mode, level)
  if not veh then return end
  local cmd = M.VEH_CTL .. string.format('earthRally_ctl(%q, %.2f)', mode, level or 0)
  pcall(function() veh:queueLuaCommand(cmd) end)
  if mode ~= 'off' then ctlCars[carKey(veh)] = veh end
end
M._vehCtl = vehCtl

-- The car held still (the game's freeze).
freeze = function(veh, on)
  local vb = rawget(_G, 'core_vehicleBridge')
  if veh and vb and vb.executeAction then pcall(vb.executeAction, veh, 'setFreeze', on) end
  if on and veh then ctlCars[carKey(veh)] = veh end
end

-- A control zone: inZone each frame. The car braked (BRAKE_LEVEL) from the moment it is in it; once it stops a sound
-- ('stopped' in that frame, 'done' a frame later) and the brake let go, or let go when it leaves the zone. keepHeld
-- (the start line): once stopped the car is held (freeze, launch control) until zoneRelease() at GO.
-- near: how close to the control's point (0 at the zone's edge, 1 at the board / the start line): the brake eases in
-- with it, from nothing at the edge to BRAKE_LEVEL at the board, so the player can roll right up to the boards and
-- tent (the user, 2026-11-12: the full brake at the edge stopped the car short of them). It never eases off again
-- in the zone (a car past the board keeps the full brake).
local function zone(inZone, dt, keepHeld, near)
  local _, veh = carPos()
  local z = run.zone
  if not z then
    if not inZone then return nil end
    z = { t = 0 }
    run.zone = z
  end
  if z.stopped then
    z.t = z.t + dt
    if keepHeld then return z.t >= M.ZONE_HOLD_S and 'done' or 'held' end
    run.zone = nil
    return 'done'
  end
  if not inZone then
    vehCtl(veh, 'off')
    run.zone = nil
    return nil
  end
  if speed() < M.STOPPED_MS then
    z.stopped = true
    vehCtl(veh, 'off')
    if keepHeld then
      freeze(veh, true)
      vehCtl(veh, 'launch')
      z.held = veh
    end
    sound(M.SOUND_STOPPED)
    return 'stopped'
  end
  -- (setting zoneBrake off: no brake, stopping in the zone still counts)
  if settings.get('zoneBrake') == false then return 'moving' end
  local want = M.BRAKE_LEVEL * math.max(0, math.min(1, near or 1))
  z.level = math.max(z.level or 0, want)
  vehCtl(veh, 'zone', z.level)
  return 'moving'
end
-- Brake, freeze and launch control handed back (GO, the end of a run), on every car they were sent to.
local function zoneRelease()
  if not run then return end
  local _, veh = carPos()
  if veh and run.zone then ctlCars[carKey(veh)] = veh end
  for _, car in pairs(ctlCars) do
    freeze(car, false)
    vehCtl(car, 'off')
  end
  ctlCars = {}
  run.zone = nil
end

-- The game's route arrows on the road to a control (core_groundMarkers, as BeamNG.Earth's GPS draws its own; the
-- GPS's destination cleared first so the two do not fight). Planned again every ROUTE_REFRESH_S.
local function routeTo(target, dt)
  local gm = rawget(_G, 'core_groundMarkers')
  if not (gm and gm.setPath) then return end
  run.routeT = (run.routeT or 0) - (dt or 0)
  if target and run.routeT > 0 and run.routeTarget == target then return end
  if target and not run.routeTarget then earth.gpsClear() end
  run.routeT, run.routeTarget = M.ROUTE_REFRESH_S, target
  if target then
    local p = target.pos
    pcall(gm.setPath, vec3(p.x, p.y, p.z or 0))
  else
    pcall(gm.setPath, nil)
  end
end
local function routeOff()
  if run and run.routeTarget then
    local gm = rawget(_G, 'core_groundMarkers')
    if gm and gm.setPath then pcall(gm.setPath, nil) end
    run.routeTarget = nil
  end
end

-- A stage loaded as the car drove up (Route to start): BeamNG.Earth's GPS, which planned the way over its own roads,
-- keeps leading while the car is more than GPS_HANDOVER_M (straight) from the control `d` and the GPS still has a
-- destination and it is still the stage's (GPS_SAME_M); the run's arrows (routeTo, which clears the GPS) from then on. The game's road map the arrows are
-- planned on may not reach that far yet. (The GPS asked once a second.)
local function gpsLeads(d, dt)
  if not run.gpsUntilM then return false end
  if d > run.gpsUntilM then
    run.gpsT = (run.gpsT or 0) - (dt or 0)
    if run.gpsT <= 0 then
      -- (still ours: a GPS sent somewhere else since leaves the way to the run's own arrows)
      local g, at = earth.gps(), run.droveIn
      run.gpsT = 1
      run.gpsOn = type(g) == 'table' and g.lat ~= nil and g.lon ~= nil and at ~= nil
        and geo.metres(g.lat, g.lon, at.lat, at.lon) <= M.GPS_SAME_M
    end
    if run.gpsOn then return true end
  end
  run.gpsUntilM = nil
  return false
end

-- The car found standing still when the stage loaded (stillAt): forgotten once it has been driven MOVED_OFF_M.
local function stillGone(at)
  if not at then return true end
  local ps = earth.pose()
  return ps and geo.metres(ps.lat, ps.lon, at.lat, at.lon) > M.MOVED_OFF_M or false
end

-- The start time said, and the co-driver's own pre-start lines (the voice packs have no "move up" line).
local function announceStart()
  say(string.format('Your start time: %s. Move up to the start line.', M.formatClock(run.startAt)), 8, 'success',
    'Checked in ' .. M.formatClock(run.atcTime or M.clock() or 0))
  rallyA.systemNote('commsCheck')
  rallyA.systemNote('beltsCheck')
end

-- (#64) The time control card's Continue: the start time given from now (the gap the check-in worked out), then said.
-- True when there was one held for it.
function M.continueAtc()
  if not (run and run.startHeld) then return false end
  run.startHeld = nil
  local now = M.clock() or 0
  run.startAt = math.ceil((now + (run.startGap or M.START_GAP_S)) / 30) * 30
  announceStart()
  return true
end
-- The card's note for the start time while it waits for Continue: '+1 min after Continue' (whole minutes, rounded up
-- over the half-minute mark it lands on), nil when none is held.
function M.startNote()
  if not (run and run.startHeld) then return nil end
  return string.format('+%d min after Continue', math.ceil(((run.startGap or M.START_GAP_S) + 30) / 60))
end

local function stepToAtc(dt)
  run.t = run.t + dt
  local p = carPos()
  -- (where its boards stand on the road once they are down; the map's point until then)
  local a = props.sitePoint('atc') or ctlGame(run.atc)
  if not (p and a) then return end
  props.update(p, earth.toGame)
  local d = math.sqrt((p.x - a.x) ^ 2 + (p.y - a.y) ^ 2)
  run.toControlM = d
  run.atcTarget = run.atcTarget or {}
  run.atcTarget.pos = { x = a.x, y = a.y, z = p.z }
  if not (run.zone and run.zone.stopped) and not gpsLeads(d, dt) then routeTo(run.atcTarget, dt) end   -- (none once stopped in the zone)
  if run.atcStill and stillGone(run.atcStill) then run.atcStill = nil end
  -- (#58: loaded behind the time control card, the car stopped within AT_BOARD_M of the board, which is wider than
  -- the zone: checked in there, where it stands)
  local radius = (run.checkInNow and not run.atcTime) and math.max(M.CONTROL_RADIUS_M, M.AT_BOARD_M)
    or M.CONTROL_RADIUS_M
  -- (Bug sweep A13, notes-1.2.4.md) the check-in armed on ENTERING the zone: a car already inside it when the run
  -- turns to the ATC must leave and come back. Not one loaded behind the time control card (checked in where it
  -- stands, #58) nor one loaded as it drove up (rolling in is its own check-in; stopped, atcStill holds it).
  if run.atcArmed == nil then run.atcArmed = d > radius or run.checkInNow ~= nil or run.drivenIn ~= nil end
  if not run.atcArmed and d > radius then run.atcArmed = true end
  -- (A6: back at the ATC's board, a car kept past it is on the ordinary rules again)
  if run.pastAtc and d <= M.CONTROL_RADIUS_M then run.pastAtc = nil end
  local zs = zone(d <= radius and not run.atcStill and run.atcArmed, dt, false, 1 - d / radius)
  if zs == 'stopped' then
    local now = M.clock()
    run.atcTime = now
    -- the next half minute at least START_GAP_S on, more when the start line is far (driven at LIAISON_MS)
    local sp = geo.pointAt(run.line, run.cum, run.startM)
    local far = math.sqrt((sp.x - a.x) ^ 2 + (sp.y - a.y) ^ 2) * M.ROAD_FACTOR
    local gap = math.max(M.START_GAP_S, far / M.LIAISON_MS + M.STOP_ALLOW_S)
    run.startGap = gap
    run.startAt = math.ceil((now + gap) / 30) * 30
    run.checks.atc = 'checked in ' .. M.formatClock(now)
    trafficOff()
    -- (#64: checked in behind the time control card: the start time is given again when Continue is pressed
    -- (M.continueAtc). The rally clock runs on under the card -- the origin move takes the pause off, and the third
    -- drive's log shows game time passing under it -- so a start time given now could run out before Continue;
    -- given at Continue, it cannot. Nothing is said behind the card)
    if run.checkInNow then run.startHeld = true else announceStart() end
  elseif zs == 'done' then
    setState('toStart')
  elseif not zs then
    -- (driven on past it to the start: the ATC missed)
    local sp = geo.pointAt(run.line, run.cum, run.startM)
    local near = (p.x - sp.x) ^ 2 + (p.y - sp.y) ^ 2 <= 100 ^ 2
    local along, off
    if near then along, off = progress(p) end
    if near and along >= run.startM - M.START_ZONE_BEFORE_M and off <= M.START_ZONE_OFF_M then
      trafficOff()
      if run.pastAtc then
        -- (A6: kept on the road past the board, where the player had it: on to the start with no penalty)
        run.checks.atc = 'kept past it'
      else
        run.checks.atc = 'missed'
        run.missedAtc = true
        say('You drove past the time control.', 5, 'warning', string.format('Time control missed: +%d s', M.MISSED_TC_PENALTY_S))
      end
      setState('toStart')
    end
  end
end

local function stepToStart(dt)
  run.t = run.t + dt
  local p = carPos()
  if not p then return end
  local along, off = progress(p)
  -- (the dressing by the car's distance along once it is by the line; by the straight distance, as on the way to the
  -- ATC, while it is still away from it)
  local onLine = off <= M.OFF_ROUTE_M
  props.update(p, earth.toGame, onLine and along or nil)
  local sp = geo.pointAt(run.line, run.cum, run.startM)
  -- (by the line only once the car is on it by the start: before that the nearest point of the stage can be well
  -- past the start -- a stage looping back by its time control, the road in meeting it partway -- and a distance
  -- gone negative is drawn as "back" by the stock readout. Off the line, or not yet by the start: straight there)
  local straight = math.sqrt((p.x - sp.x) ^ 2 + (p.y - sp.y) ^ 2)
  local byStart = onLine and straight <= M.START_NEAR_M
  run.toControlM = byStart and run.startM - along or straight
  -- (not by the start: the line followed from the start next frame, not from that later part, or it could stay
  -- locked there once the car comes by the start -- the zone never offered)
  if not byStart then run.prevAlong = run.startM end
  run.startTarget = run.startTarget or {}
  run.startTarget.pos = sp
  if not (run.zone and run.zone.stopped) and not gpsLeads(straight, dt) then
    routeTo(run.startTarget, dt)   -- (none once stopped in the zone)
  end
  if byStart and along > run.startM + 2 and off <= M.START_ZONE_OFF_M and not run.zone then
    if not run.overLine then say('Back up behind the start line.', 3, 'warning') end
    run.overLine = true
    return
  end
  run.overLine = false
  -- Put there and not yet driven: the zone is not offered at all, so a car standing where the mod set it down
  -- cannot be mistaken for one that drove up and stopped. It lifts as soon as the car has moved MOVED_OFF_M along
  -- the line, which is the player setting off -- and until then they can sit as long as the world needs.
  if run.startPlaced then
    local ps = earth.pose()
    if ps and geo.metres(ps.lat, ps.lon, run.startPlaced.lat, run.startPlaced.lon) > M.MOVED_OFF_M then
      run.startPlaced = nil
    end
  end
  local zs = zone(M.onStartLine(along, off, run.startM, run.startPlaced ~= nil), dt,
    true, 1 - (run.startM - along) / M.START_ZONE_BEFORE_M)
  if zs == 'stopped' then
    routeOff()
    run.staged = p              -- (where it stopped: moving away from here before GO is a jump start)
    trafficOff()                -- (a stage with no ATC: here; else already at the check-in)
    local now = M.clock()
    if not run.startAt and (run.missedAtc or run.pastAtc) then
      -- the ATC driven past: a start time as if checked in here, and the penalty (none when kept past it, A6)
      run.startAt = math.ceil((now + M.START_GAP_S) / 30) * 30
      say('Start time ' .. M.formatClock(run.startAt) .. '. Wait for it.', 5, 'info')
    elseif not run.startAt then
      run.startAt = now + M.NO_ATC_START_S
    elseif now > run.startAt then
      -- late at the start: the next half minute, and a penalty for each minute (or part) late
      local newStart = math.ceil((now + M.LATE_GAP_S) / 30) * 30
      local mins = math.max(1, math.ceil((now - run.startAt) / 60))
      run.latePenalty = mins * M.LATE_PENALTY_S
      run.checks.lateMinutes = mins
      say('New start time ' .. M.formatClock(newStart) .. '.', 6, 'warning',
        string.format('Late at the start: +%d s', run.latePenalty))
      run.startAt = newStart
      rallyA.systemNote('rescheduled')
    else
      -- (how to skip the wait is in the HUD's strip, by the device in use)
      say('Start time ' .. M.formatClock(run.startAt) .. '. Wait for your minute.', 5, 'info')
    end
  elseif zs == 'done' then
    -- (the co-driver from the start afresh: whatever it picked up on the way here is dropped)
    rallyA.resync()
    setState('waitStart')
    run.lastShown = nil
  end
end

-- The start line across the road (white, edge to edge where the road's width is known), drawn while the car is near.
local lineColor = nil
local function drawStartLine()
  if not (run and run.line and debugDrawer and debugDrawer.drawSquarePrism) then return end
  local s = run.state
  if not (s == 'toAtc' or s == 'toStart' or s == 'waitStart' or (s == 'running' and (run.clock or 0) < 10)) then return end
  local p = carPos()
  -- (J65: the line's ends worked out once per stage line -- a world shift gives a new run.line -- not every frame)
  local c = run.startLineAt
  if not (c and c.line == run.line and c.startM == run.startM) then
    local sp, dir = geo.pointAt(run.line, run.cum, run.startM)
    if not sp then return end
    c = { line = run.line, startM = run.startM, sp = sp, dir = dir }
    run.startLineAt = c
  end
  local sp, dir = c.sp, c.dir
  if not p or (p.x - sp.x) ^ 2 + (p.y - sp.y) ^ 2 > M.START_LINE_SHOW_M ^ 2 then return end
  if not run.startHalf then
    local road = props.roadAt(sp.x, sp.y, dir)
    run.startHalf = road and road.half or 3.5
  end
  if not c.a then
    local h = run.startHalf
    local rx, ry = dir.y, -dir.x
    local z = (sp.z or p.z) + 0.04
    c.a, c.b = vec3(sp.x - rx * h, sp.y - ry * h, z), vec3(sp.x + rx * h, sp.y + ry * h, z)
    c.size = Point2F(0.03, 0.45)
  end
  lineColor = lineColor or ColorF(1, 1, 1, 0.95)
  local ok = pcall(debugDrawer.drawSquarePrism, debugDrawer, c.a, c.b, c.size, c.size, lineColor)
  if not ok then run.noStartLine = true end
end
M._drawStartLine = drawStartLine

local function stepWaitStart(dt)
  run.t = run.t + dt
  routeOff()                   -- (no route arrows at the start, nor on the stage)
  local p = carPos()
  if p then props.update(p, earth.toGame, run.startM) end
  local left = run.startAt - M.clock()
  -- held on the line until GO (the freeze, launch control on), so the player can rev without moving; moving off
  -- before GO (a held car that was not, e.g. a switched car) is still a jump start (the stage clock runs from the start)
  run.staged = run.staged or p
  -- (a rewind or a reset moves the car in an instant: it waits from where it was put, no jump start for it -- only a
  -- car that drives off is one)
  -- (only where it gains nothing: not past the line -- a car put ahead is a jump start; behind, on the road or off it, is
  -- no gain)
  local putOk = false
  if p and run.stagedLast and geo.dist2d(p, run.stagedLast) > M.PUT_STEP_M then
    local along, off = geo.follow(run.line, run.cum, p, run.prevAlong, M.FOLLOW_BACK_M, M.FOLLOW_AHEAD_M, M.OFF_ROUTE_M)
    putOk = along ~= nil and along <= run.startM + 3
  end
  if putOk then
    log('I', logTag, string.format('on the line: the car put %.1f m away (a rewind or a reset): waiting from there',
      geo.dist2d(p, run.stagedLast)))
    run.staged = p
  end
  run.stagedLast = p or run.stagedLast
  if p and run.staged and not run.jumpStart and geo.dist2d(p, run.staged) > M.JUMP_START_M then
    run.jumpStart = true
    run.jumpStartAt = M.clock()
    rallyA.systemNote('falseStart')
    log('I', logTag, 'jump start: +' .. M.JUMP_START_PENALTY_S .. ' s')
  end
  -- the co-driver: "30 seconds", "good luck"; "10 seconds" and the first note; 5..1; go and the first note again
  local before = run.prevLeft or math.huge
  run.prevLeft = left
  if before > 30 and left <= 30 and left > 25 then
    rallyA.systemNote('warningSeconds30')
    rallyA.systemNote('precountdown')
  end
  if before > 10 and left <= 10 and left > 5.5 then rallyA.systemNote('warningSeconds10') end
  local n = math.ceil(left)
  if n >= 1 and n <= 5 and n ~= run.lastShown then
    run.lastShown = n
    rallyA.systemNote('countdown' .. n)       -- (the numeral on screen: the HUD's, hudFrame show.bigCount)
  end
  if left <= 0 then
    zoneRelease()              -- (the car let go in the frame of the GO call)
    rallyA.notesOn(true)       -- (the stage's notes from GO only)
    rallyA.systemNote('countdowngo')        -- (GO on screen: the HUD's, hudFrame show.go)
    -- (the first note is the engine's own: its 'immediate' note, read as the car pulls away. Calling it ourselves and
    -- marking it called froze the engine's step to the next note, which only moves on when it plays one itself.)
    run.clock = -left          -- (from the minute itself, not this frame)
    setState('running')
    pcall(stats.stageStarted, run)     -- (a run, for the stats, from GO: driving to the start is not one)
  end
end

-- Skipping the wait on the start line, as the game's rally mode does (flowgraph rallySuperCountdown): the game's
-- Interact control (gameplay_interact: Shift+E, the modifier + Y on a pad) while held on the line, stopped, more than
-- SKIP_TO_S before the start, moves the rally clock on to SKIP_TO_S before it (the start tree's clock with it); the 30 s
-- and 10 s calls are passed over, so only 5-4-3-2-1-go plays. Not again for SKIP_DEBOUNCE_S.
M.SKIP_TO_S = 6
M.SKIP_DEBOUNCE_S = 2
M.SKIP_MAX_MS = 2 / 3.6          -- (stopped: under 2 km/h)
function M.canSkip()
  if not (run and run.state == 'waitStart' and run.startAt and run.clockBase) then return false end
  if run.jumpStart or (run.skipAt and run.t - run.skipAt < M.SKIP_DEBOUNCE_S) then return false end
  if speed() >= M.SKIP_MAX_MS then return false end
  return run.startAt - M.clock() > M.SKIP_TO_S + 0.5
end

function M.skipCountdown()
  if not M.canSkip() then return false end
  local left = run.startAt - M.clock()
  run.clockRun = run.clockRun + (left - M.SKIP_TO_S)
  -- (a timed rally: its clock moved on with it, as at the game's own skip)
  if run.rcDay and M.rallyClock and M.rallyClock.shift then pcall(M.rallyClock.shift, left - M.SKIP_TO_S) end
  run.prevLeft = M.SKIP_TO_S        -- (the 30 s and 10 s calls passed over)
  run.skipAt = run.t
  run.checks.skippedS = (run.checks.skippedS or 0) + (left - M.SKIP_TO_S)
  log('I', logTag, string.format('start countdown skipped: %.0f s on', left - M.SKIP_TO_S))
  return true
end

-- (the game's Interact control: main.lua passes on its hook)
function M.onGameplayInteract() return M.skipCountdown() end

-- (the rally-loop plan, item 3) Split times: SPLITS_AT of the timed span (start to flying finish), each crossed on
-- run.along, against the splits of your best run on the stage (events.bestSplits: any mode, a rally's passes too).
-- run.splits = { timeS... } as they are passed; run.splitShow = { n, timeS, gapS, at = run.clock } for SPLIT_SHOW_S.
M.SPLITS_AT = hudFrame.SPLITS_AT
-- (progress can jump ahead in one frame -- a hairpin, where the line's later leg is near and the follow looks up to
-- FOLLOW_AHEAD_M on: a split is crossed only on progress the car could have driven since the last one trusted, at its
-- speed (SPLIT_MAX_MS when not known) plus SPLIT_SLACK_M)
M.SPLIT_SLACK_M = 25
M.SPLIT_MAX_MS = 70
local function splitsTick(spd)
  if run.splitBest == nil then
    local ok, b = pcall(events.bestSplits, run.event.id, run.stage.id, run.lineKey)
    run.splitBest = (ok and b) or false
  end
  run.splits = run.splits or {}
  local span = (run.finishM or 0) - (run.startM or 0)
  if span <= 0 then return end
  local a, tr = run.along or 0, run.splitTrust
  if not tr or a <= tr.along then
    run.splitTrust = { along = a, clock = run.clock }
  else
    local dt = math.max(0, (run.clock or 0) - (tr.clock or 0))
    local v = tonumber(spd) or M.SPLIT_MAX_MS
    if a - tr.along <= v * dt + M.SPLIT_SLACK_M then run.splitTrust = { along = a, clock = run.clock } end
  end
  local done = run.splitTrust.along - run.startM
  while #run.splits < #M.SPLITS_AT and done >= span * M.SPLITS_AT[#run.splits + 1] do
    local n = #run.splits + 1
    local t = run.clock
    run.splits[n] = t
    local b = run.splitBest and run.splitBest.splits and tonumber(run.splitBest.splits[n])
    run.splitShow = { n = n, timeS = t, gapS = b and (t - b) or nil, at = run.clock }
    log('I', logTag, string.format('split %d: %s%s', n, M.formatTime(t),
      b and string.format(' (%+.1f s)', t - b) or ''))
  end
end
M._splitsTick = function(r, spd) local was = run run = r splitsTick(spd) run = was end

M.splitRows = hudFrame.splitRows

-- The stage's surface from the drive (surface.lua): every SURFACE_EVERY_S the car is asked what ground its wheels
-- are on, and the answer (M.groundSample, called back by the car) is kept with how far along the stage it was. At the
-- finish the samples become the stage's driven surface (events.saveDrivenSurface).
-- UNVERIFIED IN GAME: the vehicle side reads each wheel's contact material (wheels.wheelRotators[i].contactMaterialID1)
-- and its name from the particle materials table. Every step is guarded: a car that cannot say leaves no samples,
-- and with none the menu simply shows no driven surface.
M.SURFACE_EVERY_S = 0.5
M.VEH_GROUND = [[
rawset(_G, 'earthRally_ground', function()
  local names = {}
  pcall(function()
    local mt = particles.getMaterialsParticlesTable()
    for _, w in pairs(wheels.wheelRotators or {}) do
      local id = w.contactMaterialID1
      local m = id and id >= 0 and mt and mt[id]
      if m and m.name then names[#names + 1] = m.name end
    end
  end)
  obj:queueGameEngineLua(string.format('earthRally_main.groundSample(%q)', table.concat(names, ',')))
end)
earthRally_ground()
]]
local function surfaceTick(dt, veh)
  run.surfT = (run.surfT or 0) + dt
  if run.surfT < M.SURFACE_EVERY_S or not veh then return end
  run.surfT = 0
  pcall(function() veh:queueLuaCommand(M.VEH_GROUND) end)
end

-- The car's answer: its wheels' ground models, comma-separated. The most common kind among them, at the car's place
-- along the stage now.
function M.groundSample(names)
  if not run or run.state ~= 'running' or type(names) ~= 'string' then return end
  run.surfAsked = (run.surfAsked or 0) + 1
  if names == '' then return end
  local count, best, bestN = {}, nil, 0
  for n in names:gmatch('[^,]+') do
    local k = surface.ofGround(n)
    run.surfNames = run.surfNames or {}
    run.surfNames[n] = (run.surfNames[n] or 0) + 1
    if k then
      count[k] = (count[k] or 0) + 1
      if count[k] > bestN then best, bestN = k, count[k] end
    end
  end
  local span = (run.finishM or 0) - (run.startM or 0)
  if not best or span <= 0 then return end
  local f = ((run.along or 0) - run.startM) / span
  if f < 0 or f > 1 then return end
  run.surf = run.surf or {}
  run.surf[#run.surf + 1] = { f, best }
end

local function stepRunning(dtSim)
  routeOff()
  run.clock = run.clock + dtSim
  if not earth.ready() then run.checks.notReadyS = run.checks.notReadyS + dtSim end
  local st = rallyA.status()
  if st and st.lastCalled and st.lastCalled ~= run.lastNote then
    run.lastNote = st.lastCalled
    run.checks.notesCalled = run.checks.notesCalled + 1
    -- (#65: one line per note, so a stage with no calls can be told from one whose calls were never heard)
    log('I', logTag, string.format('co-driver: note %s of %s called at %.0f m', tostring(st.lastCalled),
      tostring(st.notes), (run.along or 0) - (run.startM or 0)))
    if run.checks.shifts > 0 then run.checks.notesCalledAfterShift = run.checks.notesCalledAfterShift + 1 end
  end
  if earth.rebasing() then return end
  local p, veh = carPos()
  if not p then return end
  local along, off = progress(p)
  props.update(p, earth.toGame, along)
  run.along, run.off = along, off
  pcall(splitsTick, speed())
  pcall(surfaceTick, dtSim, veh)
  if run.online then
    local okP, pose = pcall(earth.pose)
    if okP and pose then online.runSample(run.online, run.clock, pose.lat, pose.lon) end
  end
  if off > run.checks.maxOffM then run.checks.maxOffM = off end
  -- off route (a wrong turn): on beyond OFF_ROUTE_M, off again within OFF_ROUTE_CLEAR_M; the way back to the line (its
  -- point level with the car) against the car's heading, for the HUD's arrow
  local onOff, clearOff = M.OFF_ROUTE_ON_ROAD_M, M.OFF_ROUTE_ON_ROAD_CLEAR_M
  local pt = run.line[geo.segAt(run.cum, along)]
  if pt and pt.gap then onOff, clearOff = M.OFF_ROUTE_M, M.OFF_ROUTE_CLEAR_M end
  local wasOff = run.offRoute == true
  if off > onOff then run.offRoute = true elseif off <= clearOff then run.offRoute = false end
  -- (logged on each change: in game, "not detected" told apart from "not shown")
  if (run.offRoute == true) ~= wasOff then
    log('I', logTag, string.format('%s (%.0f m from the stage line at %.0f m; threshold %d m%s)',
      run.offRoute and 'off route' or 'back on route', off, along - (run.startM or 0), run.offRoute and onOff or clearOff,
      pt and pt.gap and ', no road on the map here' or ''))
  end
  if run.offRoute then
    local back = geo.pointAt(run.line, run.cum, along)
    local okD, d = pcall(function() return veh:getDirectionVector() end)
    run.backBearing = okD and d and hudFrame.relBearing({ x = d.x, y = d.y }, p, back) or nil
  else
    run.backBearing = nil
  end
  if along >= run.finishM and off <= (run.finishInGap and M.FINISH_OFF_GAP_M or M.FINISH_OFF_M) then
    sound(M.SOUND_FINISH)
    -- (the stage is over: with a stop control the co-driver reads the road on to it, #47 -- its notes end there --
    -- else no more calls)
    if not run.stopCtl then rallyA.notesOn(false) end
    run.offRoute, run.backBearing = false, nil
    run.stageTime = run.clock
    local resetPen = run.resetPenS or 0
    run.penalty = (run.jumpStart and M.JUMP_START_PENALTY_S or 0) + (run.latePenalty or 0)
      + (run.missedAtc and M.MISSED_TC_PENALTY_S or 0) + resetPen
    local time = run.clock + run.penalty
    local checks = run.checks
    run.bestBefore = events.best(run.event.id, run.stage.id)      -- (the best before this run: the HUD's difference)
    local best = run.bestBefore
    if not run.inRally then best = events.addResult(run.event.id, run.stage.id, { finished = true, timeS = time, stageS = run.clock,
      penaltyS = run.penalty, jumpStart = run.jumpStart == true, lateMinutes = checks.lateMinutes,
      missedAtc = run.missedAtc == true, resets = run.resets or 0, resetPenaltyS = resetPen, line = checks.line,
      lineKey = run.lineKey, lineM = math.floor(run.finishM - run.startM + 0.5), lineStart = run.lineStart,
      lineFinish = run.lineFinish, splits = (run.splits and #run.splits == #M.SPLITS_AT) and run.splits or nil,
      startAt = M.formatClock(run.startAt), date = os.date('!%Y-%m-%dT%H:%M:%SZ'), checks = checks }) end
    -- (a rally's pass: kept apart from the stage's runs -- not a single-stage time, not on its boards -- for its splits,
    -- so the next run on the stage, in any mode, has them to beat)
    if run.inRally and run.splits and #run.splits == #M.SPLITS_AT then
      pcall(events.addRallyPass, run.event.id, run.stage.id, { timeS = time, splits = run.splits,
        lineKey = run.lineKey, date = os.date('!%Y-%m-%dT%H:%M:%SZ') })
    end
    run.finalTime, run.best = time, best
    -- (what the tyres were on, kept as the stage's driven surface)
    local okS, parts = pcall(surface.fromSamples, run.surf)
    if okS and parts then pcall(events.saveDrivenSurface, run.event.id, run.stage.id, parts) end
    -- (for the in-game check of the ground sampling: how many answers came back, the ground names the wheels read
    --  and how many samples counted; an unknown name here is added to surface.lua GROUND)
    pcall(function()
      local seen = {}
      for nm, c in pairs(run.surfNames or {}) do seen[#seen + 1] = string.format('%s %d%s', nm, c, surface.ofGround(nm) and '' or ' (unknown)') end
      table.sort(seen)
      log('I', logTag, string.format('surface: %d answers, %d samples counted, %s; ground: %s', run.surfAsked or 0,
        #(run.surf or {}), (okS and parts) and 'saved' or 'not saved', #seen > 0 and table.concat(seen, ', ') or 'none'))
    end)
    pcall(M.noteCar)
    pcall(stats.stageEnded, run, 'finished')
    run.sinceFinish = 0
    if run.online then
      local okO, errO = pcall(M.sendOnline, time)
      if not okO then log('E', logTag, 'online: the run was not sent: ' .. tostring(errO)) end
    end
    if run.inRally and M.onFinished then
      -- (a timed rally: its start and finish on the rally clock, for the stage's time out)
      local okF, errF = pcall(M.onFinished, { timeS = time, stageS = run.clock, penaltyS = run.penalty,
        startT = M.rallyTimeOf(run.startAt), finishT = M.rallyTimeOf(M.clock()) })
      if not okF then log('E', logTag, 'rally: the finish was not taken: ' .. tostring(errF)) end
    end
    log('I', logTag, 'run checks: ' .. dumps(checks))
    local title = string.format('%s: %s', run.stage.name, M.formatTime(time))
    local text = (run.bestBefore == nil and 'Your first time on this stage.') or
      (time < run.bestBefore and string.format('A new best (%.1f s faster).', run.bestBefore - time)) or
      ('Best ' .. M.formatTime(run.bestBefore) .. '.')
    if run.stopCtl then
      setState('toStop')
      say(text .. ' Drive on to the stop control and stop at it.', 8, 'success', title)
    else
      say(text, 8, 'success', title)
      M.wrapUp()
    end
  end
end

-- The car at the finish: run.carName, and run.carClass 'stock' (one of the game's own presets, untouched) or 'open'
-- (online.boardFor). The class is only about the car (the owner, 2026-11-18, #75): the reset penalty and a full
-- rally's own recovery do not change it.
function M.noteCar()
  local cv = rawget(_G, 'core_vehicles')
  local okD, d = false, nil
  if cv and cv.getCurrentVehicleDetails then okD, d = pcall(cv.getCurrentVehicleDetails) end
  d = okD and d or nil
  local cls, why = online.boardFor(d)
  run.carClass, run.carName = cls, online.carName(d)
  log('I', logTag, 'car class ' .. tostring(cls) .. ' (' .. tostring(why) .. '): ' .. tostring(run.carName))
end

-- The run to the leaderboard (online.lua): its time, the car and which board (run.carClass), its last place at the
-- flying finish.
function M.sendOnline(time)
  if not run.carClass then M.noteCar() end
  local pose = earth.pose()
  local h = run.online
  online.runFinish(h, { timeS = time, penaltyS = run.penalty or 0, driveS = run.clock,
    car = run.carName, board = run.carClass, lat = pose and pose.lat, lon = pose and pose.lon })
  run.online = nil
  -- (a first pass: sent once the live recce has the whole line, which may be a little after the finish: liveTick)
  if h and h.firstPass then
    run.onlineWait = h
    M.onlineLine()
  end
end

-- A first pass waiting for its whole line (sendOnline): sent with the stage as the whole line has it, the stage the
-- next run is timed on (events.timedSpan of the line saved).
function M.onlineLine()
  local h, lr = run and run.onlineWait, run and run.live
  if not (h and lr and lr.final and lr.source) then return end
  run.onlineWait = nil
  local span = events.timedSpan(lr.source, run.stage)
  local desc = span and online.stageDesc(run.event.name, run.stage.name, span.start, span.finish, span.lengthM)
  if desc then online.runLine(h, desc)
  else online.runDrop(h, 'the stage\'s line has no start and finish', run.event.id, run.stage.id) end
  log('I', logTag, 'online: a first pass ' .. (desc and 'sent with its whole line' or 'not sent: no start and finish on its line'))
end

local function stepToStop(dt)
  run.t = run.t + dt
  local p = carPos()
  local b = props.sitePoint('stop') or ctlGame(run.stopCtl)
  if not (p and b) then return end
  -- (the car's distance along still given past the finish, so the stage's dressing behind it is taken away; looked for
  -- only from just behind where it was to FOLLOW_AHEAD_M on, and kept as it was once the car is off the line: on the
  -- way to the stop control it often is, and progress() would search the whole line every frame)
  local last = run.prevAlong or run.finishM
  local lo = geo.segAt(run.cum, math.max(0, last - M.FOLLOW_BACK_M))
  local hi = math.min(#run.line - 1, geo.segAt(run.cum, last + M.FOLLOW_AHEAD_M))
  local _, _, a, off = geo.locate(run.line, run.cum, p, lo, hi)
  if off <= M.OFF_ROUTE_M then run.prevAlong = a end
  props.update(p, earth.toGame, run.prevAlong or last)
  local d = math.sqrt((p.x - b.x) ^ 2 + (p.y - b.y) ^ 2)
  run.toControlM = d
  run.stopTarget = run.stopTarget or {}
  run.stopTarget.pos = { x = b.x, y = b.y, z = p.z }
  if not (run.zone and run.zone.stopped) then routeTo(run.stopTarget, dt) end   -- (none once stopped in the zone)
  local zs = zone(d <= M.STOP_CONTROL_RADIUS_M, dt, false, 1 - d / M.STOP_CONTROL_RADIUS_M)
  if zs == 'stopped' then
    routeOff()
    run.checks.stopControl = 'stopped ' .. M.formatClock(M.clock())
  elseif zs == 'done' then
    M.wrapUp()
  end
end

local tidy        -- (below)
local sitesTick   -- (below)

-- The results card (the HUD's, at the stop control; at the flying finish without one): open from the stage's end until
-- the player picks Next stage / Retry / Rally menu, drives RESULTS_CLOSE_M on from where the car came to rest, or
-- RESULTS_TIMEOUT_S passes. The stage layout (where the card is) stays until then.
function M.closeResults()
  if not (run and run.resultsOpen) then return end
  run.resultsOpen = false
  if run.state == 'finished' and not run.tidyIn then layoutOff() end
end
resultsUpdate = function(dt)
  -- (a full rally's card does not time out -- it carries the stage's places -- but driving on to the next stage
  -- closes it, as on a single stage: the transit is the way on, 1.7.0)
  run.resultsT = (run.resultsT or 0) + dt
  if not run.inRally and run.resultsT > M.RESULTS_TIMEOUT_S then M.closeResults() return end
  local p = carPos()
  if not p then return end
  -- (a rally's card: also put away once the car is well clear of where it opened, stopped there or not -- else a car
  -- that never stops after the flying finish would keep the next stage from loading)
  if run.inRally then
    run.openPos = run.openPos or p
    if geo.dist2d(p, run.openPos) > M.RESULTS_RALLY_CLOSE_M then M.closeResults() return end
  end
  if not run.restPos then
    if speed() < M.STOPPED_MS then run.restPos = p end
  elseif geo.dist2d(p, run.restPos) > M.RESULTS_CLOSE_M then
    M.closeResults()
  end
end

------------------------------------------------------------------------------------------ Route to start (GitHub #19)
-- Route to start arms the stage; driven to within APPROACH_M of its ATC (its start with none) it is loaded as Run
-- stage would load it, without the teleport and with the car left where it is (M.start's drivenIn). Not loaded
-- first and routed to after: from far away a run would move the world's origin to a stage the car is nowhere near
-- and plan its arrows on a road map BeamNG.Earth has not streamed in yet.
--   Disarmed by: the route cleared or another destination set on BeamNG.Earth's map before the car got there; Run
--   stage, a recce or an auto recce (main.lua); Stop the run, the level left (M.abort).
--   Waits while another run is under way; a finished one (its results card) is put away for it.

-- Armed for this stage. Returns true, or false with no place to go.
-- opts (1.7.0, a full rally's transit, rallyRun.lua): { sticky = true (kept whatever the GPS says, and armed again
-- when the stage is driven away from), title (the HUD's name for it), rally = true, startOpts (M.start's opts),
-- onStart() (called once the stage is loaded), atBoard / onArrive / onAsk (#40, #58: below) }.
function M.armApproach(event, stage, opts)
  local lat, lon, kind = M.arrivalPoint(stage)
  if not lat then approach = nil return false end
  opts = type(opts) == 'table' and opts or {}
  -- (a BeamNG.Earth that cannot say where its GPS goes: a cleared or changed route could not be told, and the stage
  --  would load whenever the car came by. The route alone then, as before 1.6.2)
  if not opts.sticky and earth.gps() == false then approach = nil return false end
  approach = { event = event, stage = stage, lat = lat, lon = lon, kind = kind, t = 0, sticky = opts.sticky,
    title = opts.title, rally = opts.rally, startOpts = opts.startOpts, onStart = opts.onStart,
    -- (#40: a rally's stage with an ATC loads at the ATC itself, behind the time control card: onArrive)
    atBoard = opts.atBoard and kind == 'ATC' or nil, onArrive = opts.onArrive,
    -- (#58: stopped at the board, onAsk() raises "Load the stage?"; M.answerLoad answers it)
    onAsk = opts.atBoard and kind == 'ATC' and opts.onAsk or nil }
  log('I', logTag, string.format('route to %s: armed, the stage loads %d m from its %s', stage.name, M.APPROACH_M, kind))
  return true
end
function M.disarmApproach(why)
  if approach and why then log('I', logTag, 'route to ' .. approach.stage.name .. ': disarmed (' .. why .. ')') end
  -- (#40: the time control put out ahead of a stage that is not loaded: taken away with the approach)
  local s = props.site('atc')
  if s and s.forStage and not (run and run.state ~= 'finished' and run.state ~= 'failed') then props.dropSite('atc') end
  approach = nil
end
function M.approaching() return approach end

-- (#40) The ATC's boards and tent alone, before its stage is loaded: put down as the car comes near, so the time
-- control is there to stop at. Its site as the run's own setupProps sets it (facing the way on to the start, on its
-- road). True once set.
M.AT_BOARD_M = 25              -- stopped this close to the ATC's board: asked to load the stage (#58), behind the card
M.AT_BOARD_RAW_M = 60          -- ... this close to the map's ATC point when the boards have no road point
M.AT_BOARD_START_M = 60        -- ... or stopped this close to the start line (the ATC driven past)
M.AT_BOARD_NEAR_M = 400        -- looked at every frame from this close
M.STOP_HINT_M = 300            -- the HUD's "Stop at the ... board" line from this close (#67)
function M.controlProps(event, stage)
  local had = props.site('atc')
  if had and had.forStage == stage.id then return true end
  local ctl = stage.controls or {}
  local st0 = ctl.start or (stage.line and stage.line[1] and { lat = stage.line[1][1], lon = stage.line[1][2] })
  if not (M.stageAtc(stage) and st0) then return false end
  local a = ctlGame(ctl.atc)
  local sx, sy = earth.toGame(st0.lat, st0.lon, 0)
  if not (a and sx) then return false end
  local site = props.setSite('atc', ctl.atc.lat, ctl.atc.lon, { x = sx - a.x, y = sy - a.y })
  site.toward, site.away = { lat = st0.lat, lon = st0.lon }, nil
  site.road = events.controlOnRoad(event.id, stage.id, 'atc', ctl.atc)
  site.forStage = stage.id
  log('I', logTag, 'route to ' .. stage.name .. ': its time control put out ahead of the stage')
  return true
end

-- At the ATC (atBoard): stopped at its board. Returns true then. (#58: only stopped -- rolling over the board or on
-- past it to the start loads nothing, the GPS keeps pointing back to it. Not yet (M.answerLoad) holds it until the car
-- has left the board's radius and stops at it again.)
local function atBoard(a, p)
  local gp = carPos()
  if not gp then return false end
  -- (the world's origin moved since the boards went down: put down again in the new frame)
  worldShifted()
  pcall(M.controlProps, a.event, a.stage)
  props.update(gp, earth.toGame)
  local b = props.sitePoint('atc')
  -- (no road point for the boards: the map's own ATC point, which can lie off the road where the car cannot get
  -- within AT_BOARD_M of it: a wider ring round it then)
  local raw = b == nil
  -- (the stage's ATC as the run takes it: one left out past the start, A10, is no board; its start then is)
  local atc0 = M.stageAtc(a.stage)
  b = b or ctlGame(atc0 or a.stage.controls.start)
  if not b then return false end
  local d = math.sqrt((gp.x - b.x) ^ 2 + (gp.y - b.y) ^ 2)
  a.boardM = d
  local st0 = a.stage.controls.start
  local there = d <= M.AT_BOARD_M or (raw and d <= M.AT_BOARD_RAW_M)
    or (st0 and p.lat and geo.metres(p.lat, p.lon, st0.lat, st0.lon) <= M.AT_BOARD_START_M) or false
  if not there then a.declined = nil end
  -- stopped at the board (or on at the start line, the ATC missed): there, whichever way the car came
  if there and (p.speed or 0) < M.STOPPED_MS then return not a.declined end
  if not a.toldStop and d < 300 then
    a.toldStop = true
    say("Stop at the time control's red board.", 6, 'info', a.title or a.stage.name)
  end
  return false
end

local loadApproach        -- (below)
local function stepApproach(dt)
  local a = approach
  a.t = a.t - (dt or 0)
  if a.t > 0 then return end
  a.t = M.APPROACH_POLL_S
  local p = earth.pose()
  if not (p and p.lat) then return end
  local dist = geo.metres(p.lat, p.lon, a.lat, a.lon)
  if a.atBoard and dist <= M.APPROACH_M then
    -- (the stage loads at the board, not 1 km out: until then only the ATC's own boards, looked at every frame near)
    if run and run.state ~= 'finished' and run.state ~= 'failed' then return end
    if run and run.inRally and run.resultsOpen then return end
    if dist <= M.AT_BOARD_NEAR_M then a.t = 0 end
    if not atBoard(a, p) then return end
    -- (#58: stopped at the board, the player is asked first -- "Load the stage?" -- and it loads on the answer)
    if a.onAsk then
      if not a.asked then
        a.asked = true
        log('I', logTag, 'route to ' .. a.stage.name .. ': stopped at its time control, asked to load it')
        pcall(a.onAsk)
      end
      return
    end
  end
  if dist > M.APPROACH_M then
    if a.sticky then return end
    -- (false: this BeamNG.Earth cannot say where its GPS goes any more: not armed without it, armApproach)
    local g = earth.gps()
    if not (type(g) == 'table' and g.lat and g.lon and geo.metres(g.lat, g.lon, a.lat, a.lon) <= M.GPS_SAME_M) then
      M.disarmApproach('the route was cleared or changed')
    end
    return
  end
  if run and run.state ~= 'finished' and run.state ~= 'failed' then
    if run.stage.id == a.stage.id and run.event.id == a.event.id then M.disarmApproach('the stage is already loaded') end
    return
  end
  -- (a rally's results card waits for its answer, or for the car to drive on: resultsUpdate)
  if run and run.inRally and run.resultsOpen then return end
  loadApproach(a)
end

-- The armed stage loaded (stepApproach, or the answer to "Load the stage?"). Returns whether it started, and why not.
-- (quiet: the caller says the failure itself)
loadApproach = function(a, quiet)
  approach = nil
  log('I', logTag, 'route to ' .. a.stage.name .. ': near its ' .. a.kind .. ', the stage loads')
  local opts = {}
  for k, v in pairs(a.startOpts or {}) do opts[k] = v end
  opts.drivenIn = { lat = a.lat, lon = a.lon }
  if a.atBoard then opts.checkInNow = true end
  local ok, why = M.start(a.event, a.stage, opts)
  if not ok then
    -- (a rally's transit: tried again shortly, said once a minute, not on every try)
    a.fails = (a.fails or 0) + 1
    if not quiet and (not a.sticky or a.fails % 12 == 1) then
      say('Could not get ' .. a.stage.name .. ' ready: ' .. tostring(why) ..
        (a.sticky and '. Trying again; Save and quit on the time card (Ctrl+Alt+K) if it keeps failing.' or ''),
        8, 'warning', 'Earth Rally')
    end
    if a.sticky then a.t = 5 approach = a end
    return false, why
  end
  if a.sticky and run then run.rearm = a end
  if a.onStart then pcall(a.onStart) end
  if a.atBoard and a.onArrive then pcall(a.onArrive) end
  return true
end

-- (#58) The answer to "Load the stage?": yes loads it now; no (Not yet) leaves it armed, asked again once the car has
-- left the board and stopped at it again. Returns ok, why.
function M.answerLoad(yes)
  local a = approach
  if not (a and a.asked) then return false, 'no stage is waiting to load' end
  a.asked = nil
  if not yes then
    a.declined = true
    log('I', logTag, 'route to ' .. a.stage.name .. ': not loaded yet')
    return true
  end
  if run and run.state ~= 'finished' and run.state ~= 'failed' then return false, 'a run is under way' end
  local ok, why = loadApproach(a, true)
  if not ok then
    -- (not asked again at once, the car still stopped there: as Not yet, once it has left the board and stopped
    -- again -- the failure said, not a fresh "Load the stage?" over it every few seconds)
    a.declined = true
    log('W', logTag, 'route to ' .. a.stage.name .. ': the stage could not be got ready: ' .. tostring(why))
    return false, 'Could not get ' .. a.stage.name .. ' ready: ' .. tostring(why) ..
      '. Drive off the board and stop at it again to try again.'
  end
  return true
end

-- A stage loaded as the car drove up and then driven away from before checking in (or stopping on the line):
-- unloaded, so a player who changed their mind is not left with a stage hanging on. True when it was.
local function leftBehind(dt)
  if run.atcTime or run.missedAtc or run.staged or run.startAt then run.drivenIn = nil return false end
  run.leaveT = (run.leaveT or 0) - (dt or 0)
  if run.leaveT > 0 then return false end
  run.leaveT = M.APPROACH_POLL_S
  local p = earth.pose()
  if not (p and p.lat) or geo.metres(p.lat, p.lon, run.drivenIn.lat, run.drivenIn.lon) <= M.APPROACH_LEAVE_M then
    return false
  end
  local name, ev, st, at = run.stage.name, run.event, run.stage, run.drivenIn
  log('I', logTag, 'route to ' .. name .. ': driven away before checking in, the stage unloaded')
  local again = run.rearm
  M.abort(true)
  -- (a rally's transit: armed again whatever the GPS says, the stage loads when the car comes back)
  if again then
    again.t = 0
    approach = again
    say(name .. ' put away: you drove off. Drive back to its time control to run it.', 6, 'info', 'Earth Rally')
    return true
  end
  -- (BeamNG.Earth's GPS still showing the way there: armed again, so following its arrows back loads it again)
  local g = earth.gps()
  if type(g) == 'table' and g.lat and g.lon and geo.metres(g.lat, g.lon, at.lat, at.lon) <= M.GPS_SAME_M
      and M.armApproach(ev, st) then
    say(name .. ' put away: you drove off. Follow the arrows back to run it.', 6, 'info', 'Earth Rally')
  else
    say(name .. ' put away: you drove off. Route to start to run it.', 6, 'info', 'Earth Rally')
  end
  return true
end

-- (#66, #68) Between runs: the sites still standing -- a stage's finish and stop left behind, a rally's service board
-- and tent -- put down as the car comes near and taken away once it is LEFT_DROP_M away (props.dropFar). After a
-- world shift the rally's own are put down again and a stage's left behind dropped (worldShifted).
M.SITES_POLL_S = 0.5
M.LEFT_DROP_M = props.SPAWN_M + 50
local sitesT = 0
sitesTick = function(dt)
  sitesT = sitesT - (dt or 0)
  if sitesT > 0 then return end
  sitesT = M.SITES_POLL_S
  -- (looked at with no site too: a shift seen late would take a finish's boards put down after it for stale ones)
  worldShifted()
  if props.siteCount() == 0 then return end
  local p = carPos()
  if not p then return end
  props.update(p, earth.toGame)
  props.dropFar(p, earth.toGame, M.LEFT_DROP_M)
end

-- Every frame (main.lua).
function M.update(dtReal, dtSim)
  camUpdate(dtReal or 0)
  if approach then stepApproach(dtReal) end
  if not run or ((run.state == 'finished' or run.state == 'failed') and not run.tidyIn) then sitesTick(dtReal) end
  if not run then return end
  if run.drivenIn and run.state ~= 'finished' and run.state ~= 'failed' and leftBehind(dtReal) then return end
  run.realT = (run.realT or 0) + (dtReal or 0)
  if run.sinceFinish then run.sinceFinish = run.sinceFinish + (dtReal or 0) end
  if run.resultsOpen then resultsUpdate(dtReal or 0) end
  if not run then return end
  if not run.noStartLine then drawStartLine() end
  if run.clockBase then run.clockRun = run.clockRun + (dtSim or 0) end
  local s = run.state
  -- (#63: the car held for the origin move let go whatever ended it -- a failure too)
  if run.moveHeld and s ~= 'travel' and s ~= 'anchor' then holdForMove(false) end
  -- the game's start clock: the LED board on the start tree (props.lua), and its picture-in-picture during the
  -- countdown (gameplay_rallyStartClock, fed here). Loaded once the tree is down, for the run only: until it has a
  -- tree it looks through every static object in the scene once a second, and BeamNG.Earth's scene is large.
  if not run.clockExtTried and props.placed('start') and extensions and extensions.load then
    run.clockExtTried = true
    if not rawget(_G, M.CLOCK_EXT) then
      pcall(extensions.load, M.CLOCK_EXT)
      run.clockExtOwned = rawget(_G, M.CLOCK_EXT) ~= nil
    end
  end
  -- (J65: after GO the clock counts on by itself -- rallyStartClock.onPreRender adds the sim time to the last time fed
  --  -- so it is fed the launch and then once every START_CLOCK_FEED_S, not every frame)
  if s == 'toAtc' or s == 'toStart' or s == 'waitStart' then
    feedStartClock()
    run.clockFedAt = nil
  elseif s == 'running' and (run.clock or 0) < 8 and
         (not run.clockFedAt or (run.realT or 0) - run.clockFedAt >= M.START_CLOCK_FEED_S) then
    feedStartClock()
    run.clockFedAt = run.realT or 0
  end
  -- the stage layout held while the run has it on: a car reloaded (Ctrl+R) or replaced mid-stage put the game's own
  -- layout back, and the progress bar, the finish time and the results card were gone (in game, 2026-11-13)
  -- Only over the plain driving layouts (holdOver): the radial menu, the garage, photo mode keep theirs.
  if run.oldLayout then
    -- (held, not set once: the strips' apps say "gone" as the layout swap destroys them)
    if run.stripsHeld then earth.holdStrips(true) end
    if run.layoutCheckIn then
      run.layoutCheckIn = run.layoutCheckIn - (dtReal or 0)
      if run.layoutCheckIn <= 0 then run.layoutCheckIn = nil pcall(logLayout) end
    end
    -- (the mini map off as the car reaches the time control, or the start line on a stage with none: the swap made
    --  the frame the run's state says so, and only from one of our layouts to the other -- the radial menu, the
    --  garage, photo mode keep theirs, as below)
    local want = M.layoutFor(run)
    if want == M.STAGE_LAYOUT and run.state ~= 'finished' then run.mapOff = true end
    if want ~= run.layoutWant then
      run.layoutWant = want
      local gs = rawget(_G, 'core_gamestate')
      if M.isOurLayout(stateLayout()) and stateLayout() ~= want and gs and gs.setGameState then
        pcall(gs.setGameState, nil, want)
        log('I', logTag, 'stage layout: ' .. want .. ' (run ' .. tostring(run.state) .. ')')
      end
    end
    run.layoutHoldT = (run.layoutHoldT or 0) + (dtReal or 0)
    if run.layoutHoldT >= M.LAYOUT_HOLD_S then
      run.layoutHoldT = 0
      local gs = rawget(_G, 'core_gamestate')
      local cur = stateLayout()
      if M.holdOver(cur, run.oldLayout) and gs and gs.setGameState then
        pcall(gs.setGameState, nil, run.layoutWant or M.STAGE_LAYOUT)
        run.layoutCheckIn = M.LAYOUT_CHECK_S
        run.layoutLeft = nil
        log('I', logTag, 'stage layout back on (' .. tostring(cur) .. ' had been put on)')
      elseif not M.isOurLayout(cur) and cur ~= run.layoutLeft then
        run.layoutLeft = cur
        log('I', logTag, 'stage layout: the game put ' .. tostring(cur) .. ' on; left to it')
      elseif M.isOurLayout(cur) then
        run.layoutLeft = nil
        -- (one of ours, but not the one wanted now: a menu that put the earlier one back as it closed)
        if run.layoutWant and cur ~= run.layoutWant and gs and gs.setGameState then
          pcall(gs.setGameState, nil, run.layoutWant)
          log('I', logTag, 'stage layout: ' .. run.layoutWant .. ' put back over ' .. tostring(cur))
        end
      end
    end
  end
  if run.trafficStash then
    run.trafficHoldT = (run.trafficHoldT or 0) + (dtReal or 0)
    if run.trafficHoldT >= M.TRAFFIC_HOLD_S then run.trafficHoldT = 0 trafficHold() end
  end
  if s == 'finished' and run.tidyIn then
    run.tidyIn = run.tidyIn - (dtReal or 0)
    if run.tidyIn <= 0 then run.tidyIn = nil tidy(run.resultsOpen, true) end
  end
  -- (a stage recced as it is driven: the roads round the car read, the stage matched on, the new line taken)
  -- (on after the finish until the whole line is saved: the last read and match may land after it)
  if run.live and s ~= 'failed' and (s ~= 'finished' or
      (not run.live.saved and (run.sinceFinish or 0) < M.LIVE_AFTER_FINISH_S)) then liveTick() end
  -- (the whole line can come from the live recce's whole-stage job, saved with it, after liveTick has stopped)
  if run.onlineWait and run.live and run.live.final then pcall(M.onlineLine) end
  if run.onlineWait and s == 'finished' and (run.sinceFinish or 0) >= M.LIVE_AFTER_FINISH_S then
    pcall(online.runDrop, run.onlineWait, 'the stage\'s road was not all read', run.event.id, run.stage.id)
    log('I', logTag, 'online: a first pass not sent (its line was not whole ' .. M.LIVE_AFTER_FINISH_S .. ' s after the finish)')
    run.onlineWait = nil
  end
  if not run then return end
  -- (held off as a live recce's new line is, round GO: a reload then drops the countdown's calls)
  if run.notesStale and M.NOTES_STALE_STATES[s] and not earth.rebasing() and not liveHeld() then pcall(rebuildNotes) end
  if s == 'travel' then stepTravel(dtReal)
  elseif s == 'anchor' then stepAnchor(dtReal)
  elseif s == 'build' then stepBuild()
  elseif s == 'place' then stepPlace()
  elseif s == 'toAtc' then stepToAtc(dtSim)
  elseif s == 'toStart' then stepToStart(dtSim)
  elseif s == 'waitStart' then stepWaitStart(dtSim)
  elseif s == 'running' then
    if run.online then online.runFrame(run.online, dtReal, dtSim) end
    stepRunning(dtSim)
  elseif s == 'toStop' then stepToStop(dtSim) end
end

-- BeamNG.Earth's rebase distance back, and no more listening for origin moves.
function M.release()
  if not run then return end
  if run.oldRebase then earth.setRebaseDistance(run.oldRebase) run.oldRebase = nil end
  if run.moveHandle then earth.offMoved(run.moveHandle) run.moveHandle = nil end
end

-- Everything the run put in the game taken away (the result stays in `run` for the window until it is closed).
-- (keepLayout: the stage layout left on, for the results card)
-- (leaveSites, #66: a stage driven to its end: the finish and stop controls' boards and tent left standing where they
-- are, taken away by distance (sitesTick) or with the next stage, not the moment the car drives off)
tidy = function(keepLayout, leaveSites)
  M.keepDamage(false)
  pcall(stageWx.giveBack)   -- (plan G: the stage's weather pick, given back)
  trafficOn()
  earth.originMoved()
  zoneRelease()
  routeOff()
  M.release()
  if not keepLayout then layoutOff() end
  if leaveSites then props.leaveBehind({ ff = true, stop = true }) else props.clear() end
  startClockOff()
  rallyA.unload()
  -- (a live recce's line so far is the run's only: the stage reads its saved file, or none, again)
  -- (a first pass still waiting for its whole line: dropped when the stage is left, not when it is only tidied
  --  after its finish -- the live recce reads on for LIVE_AFTER_FINISH_S: liveTick)
  if run and run.onlineWait then pcall(M.onlineLine) end      -- (the line whole by now: sent)
  if run and run.onlineWait and not leaveSites then
    pcall(online.runDrop, run.onlineWait, 'the stage was left before its road was all read', run.event.id, run.stage.id)
    log('I', logTag, 'online: a first pass not sent (its line was not whole)')
    run.onlineWait = nil
  end
  if run and run.live then
    events.setLive(run.event.id, run.stage.id, nil)
    pcall(liveRecce.stop, run.live)
    if not run.live.saved then log('I', logTag, 'live recce: the run ended before the stage was all read: no line saved') end
  end
end

-- The stage done (at the flying finish without a stop control, else at the stop control): its result kept, the rest
-- tidied away so the player drives on in plain BeamNG.Earth.
function M.wrapUp()
  if not run then return end
  setState('finished')
  run.resultsOpen = run.finalTime ~= nil
  run.resultsT, run.restPos = 0, nil
  -- (the car let go, the route arrows off at once; the boards, the co-driver and the stage layout a few seconds
  -- later, so the stop control's tent does not vanish the moment the car stops)
  zoneRelease()
  routeOff()
  M.release()
  run.tidyIn = M.TIDY_AFTER_S
end

function M.abort(quiet)
  M.disarmApproach(run and 'a run started or stopped' or 'stopped')
  if not run then return end
  tidy()
  if not quiet and run.state ~= 'finished' then say('Run stopped.', 4, 'info') end
  pcall(stats.stageEnded, run, 'quit')
  run = nil
end

-- Where a stage's run begins: its ATC when it has one of its own (near enough the start), else its start.
-- Returns lat, lon, what ('ATC' / 'start').
function M.arrivalPoint(stage)
  local ctl = stage.controls or {}
  local st = ctl.start or (stage.line and stage.line[1] and { lat = stage.line[1][1], lon = stage.line[1][2] })
  if not st then return nil end
  local atc = M.stageAtc(stage)
  if atc then return atc.lat, atc.lon, 'ATC' end
  return st.lat, st.lon, 'start'
end

-- After a 'Go to start' teleport (to the organisers' start point, which can be metres off the road): the car put on
-- the road behind the start line, facing along the stage. On the stage's line on the roads (recce or matched) when it
-- has one; else on the road map's road beside the start; else where it stands, turned along the stage. Returns true
-- once done, and how ('stage line', 'road map', 'turned only').
function M.faceStage(stage, eventId)
  local p, veh = carPos()
  if not (p and veh and stage.line and #stage.line >= 2) then return false end
  local s = stage.controls and stage.controls.start
  local o = s and { s.lat, s.lon } or stage.line[1]
  -- 1. the stage's line on the roads: the start's point on it, the car CAR_BEHIND_LINE_M back
  local source = eventId and events.stageLine(eventId, stage.id, stage)
  if source and source.points and #source.points >= 2 then
    local pts = source.points
    local best, bestD = 1, math.huge
    for i, q in ipairs(pts) do
      local d = geo.metres(o[1], o[2], q[1], q[2])
      if d < bestD then best, bestD = i, d end
    end
    if bestD <= 200 then
      local back, ahead = pts[1], pts[#pts]
      for i = best, 1, -1 do
        back = pts[i]
        if geo.metres(pts[best][1], pts[best][2], pts[i][1], pts[i][2]) >= M.CAR_BEHIND_LINE_M then break end
      end
      for i = best + 1, #pts do
        if geo.metres(pts[best][1], pts[best][2], pts[i][1], pts[i][2]) >= M.FACE_AHEAD_M then ahead = pts[i] break end
      end
      local bx, by, bz = earth.toGame(back[1], back[2], back[3] or 0)
      local ax, ay = earth.toGame(pts[best][1], pts[best][2], 0)
      local fx, fy = earth.toGame(ahead[1], ahead[2], 0)
      if bx and ax and fx and (fx - ax) ^ 2 + (fy - ay) ^ 2 > 1 then
        local z = groundNear(bx, by, back[3] and bz or p.z) + 1.0
        markPlaced({ x = bx, y = by, z = z })
        return M.placeCar(veh, { x = bx, y = by, z = z }, { x = fx - ax, y = fy - ay, z = 0 }), 'stage line'
      end
    end
  end
  -- the map line's way at the start
  local ahead = stage.line[#stage.line]
  for i = 2, #stage.line do
    local q = stage.line[i]
    if geo.metres(o[1], o[2], q[1], q[2]) >= M.FACE_AHEAD_M then ahead = q break end
  end
  local ax, ay = earth.toGame(o[1], o[2], 0)
  local bx, by = earth.toGame(ahead[1], ahead[2], 0)
  if not (ax and bx) then return false end
  local dir = { x = bx - ax, y = by - ay }
  -- 2. the road map's road beside the start point
  local spot = M.roadSpot(ax, ay, dir, -M.CAR_BEHIND_LINE_M)
  if spot.road then
    local z = groundNear(spot.x, spot.y, spot.z or p.z) + 1.0
    markPlaced({ x = spot.x, y = spot.y, z = z })
    return M.placeCar(veh, { x = spot.x, y = spot.y, z = z }, { x = spot.dx, y = spot.dy, z = 0 }), 'road map'
  end
  -- 3. no road known here: where it stands, turned along the stage
  markPlaced(p)
  return M.placeCar(veh, { x = p.x, y = p.y, z = p.z + 0.3 }, { x = dir.x, y = dir.y, z = 0 }), 'turned only'
end

-- After a teleport to a stage's ATC (the auto recce's landing: runner.arrivalPoint): the car set down 40 m before the
-- board on the road, facing it, as Run stage would put it -- not left on the organisers' raw point, which can be off
-- the road in the bush, for the whole match. Returns true and how once done; false when the stage has no ATC of its
-- own, there is no car, or no road is found there. With no road (the road map can still be the last place's just
-- after a teleport) the car is LEFT on the raw point: inside DRIVEN_THERE_MIN_M of it, so Run stage sets it down
-- later on a road map that has caught up. Put 40 m back across a field instead, it would be kept there as "driven
-- there".
-- backM: how far before the board (CAR_BEFORE_ATC_M by default; the rally's skip transit, SKIP_BEFORE_ATC_M: inside
-- AT_BOARD_M, so the car is at the board as if driven in).
-- eventId (bug sweep A12): the car turned towards the start as it is on the stage's line on the roads (events.timedSpan,
-- the point Run stage's stepPlace turns towards), so the two pick the same road at a junction; the organisers' start
-- without it. (A string in backM's place is the event id: the auto recce's landing calls faceAtc(stage, eventId).)
M.SKIP_BEFORE_ATC_M = 10
function M.faceAtc(stage, backM, eventId)
  if type(backM) == 'string' then backM, eventId = nil, backM end
  local p, veh = carPos()
  if not (p and veh and stage.line and #stage.line >= 1) then return false end
  local lat, lon, kind = M.arrivalPoint(stage)
  if kind ~= 'ATC' then return false end
  local s = stage.controls and stage.controls.start or { lat = stage.line[1][1], lon = stage.line[1][2] }
  local source = eventId and events.stageLine(eventId, stage.id, stage)
  local span = source and events.timedSpan(source, stage)
  if span and span.start then s = { lat = span.start[1], lon = span.start[2] } end
  local a, sp = ctlGame({ lat = lat, lon = lon }), ctlGame(s)
  if not (a and sp) then return false end
  local spot = spotBeforeAtc(a, sp, p.z, backM)
  if not spot.road then return false, 'no road on the map there' end
  M.placeCar(veh, spot, { x = spot.dx, y = spot.dy, z = 0 })
  return true, 'on the road map'
end

-- (#79) The car turned where it stands to face a point (lat / lon), a little above the ground: for a skip transit's
-- landing at an ATC whose road is not on the road map yet. Returns true once done.
function M.turnToward(lat, lon)
  local p, veh = carPos()
  if not (p and veh) then return false end
  local t = ctlGame({ lat = lat, lon = lon })
  if not t then return false end
  return M.placeCar(veh, { x = p.x, y = p.y, z = p.z + 0.3 }, { x = t.x - p.x, y = t.y - p.y, z = 0 })
end

-- (1.7.3, item 4) After an auto recce whose landing found no road (faceAtc above: the road map round the car had not
-- come in yet), the car set down from the matched file's ATC instead: `atc` is its controls.atc (autoRecce
-- controlOnRoad: lat, lon the organisers' point, roadLat, roadLon on the road, offM between them, the road's bearing
-- deg either way). When the road map has its road there by now: CAR_BEFORE_ATC_M before the board on it, facing it,
-- as faceAtc means to. Without one (1.7.3, the owner, 2026-11-17: "set down on the ATC road point"): ON the matched
-- road point, at its ground height, turned along the matched road the way that leads on to the start. Not stepped
-- 40 m back across ground with no road known: Run stage sets it down properly later, as it does a car left on the
-- raw point (a road point DRIVEN_THERE_MIN_M or more from the board is remembered, so it is not read as the
-- player's parked car: D36). Only when the car is still where the landing
-- left it (within ATC_LEFT_NEAR_M of the ATC): a car the player has driven off is not moved.
-- Returns true and how, or false and why.
M.ATC_LEFT_NEAR_M = 200
function M.faceAtcFrom(stage, atc)
  local p, veh = carPos()
  if not (p and veh) then return false, 'no car' end
  if type(atc) ~= 'table' or type(atc.roadLat) ~= 'number' or type(atc.roadLon) ~= 'number'
     or type(atc.deg) ~= 'number' then
    return false, 'the matched file has no ATC on a road'
  end
  local ps = earth.pose()
  if not (ps and ps.lat) or geo.metres(ps.lat, ps.lon, atc.roadLat, atc.roadLon) > M.ATC_LEFT_NEAR_M then
    return false, 'the car is not at the ATC any more'
  end
  local s = stage.controls and stage.controls.start
    or (stage.line and stage.line[1] and { lat = stage.line[1][1], lon = stage.line[1][2] })
  if not s then return false, 'the stage has no start' end
  local a, sp = ctlGame({ lat = atc.roadLat, lon = atc.roadLon }), ctlGame(s)
  if not (a and sp) then return false, 'no world to place it in' end
  -- 1. the road map's road at the matched point, if it is there by now (the same spot faceAtc would have found)
  local spot = spotBeforeAtc(a, sp, p.z)
  if spot.road then
    M.placeCar(veh, spot, { x = spot.dx, y = spot.dy, z = 0 })
    return true, 'on the road map, at the matched ATC'
  end
  -- 2. no road map there yet: on the matched road point itself. One DRIVEN_THERE_MIN_M or more from the board Run
  -- stage measures from (the stage's own ATC, the organisers' point) would read as parked there by the player, so it
  -- is noted (D36: atcRoadPlaced) and Run stage still sets a car left on it down before the board.
  local board = (type(atc.lat) == 'number' and type(atc.lon) == 'number') and atc
    or (stage.controls and stage.controls.atc)
  local far = type(board) == 'table' and type(board.lat) == 'number' and type(board.lon) == 'number'
     and geo.metres(board.lat, board.lon, atc.roadLat, atc.roadLon) >= M.DRIVEN_THERE_MIN_M - 1
  -- turned along the matched road's bearing: a step along it in lat / lon, turned into game coordinates (the frame's
  -- north is not true north away from the origin), the way on to the start chosen of its two ways
  local r = math.rad(atc.deg)
  local mLat = math.rad(1) * 6371008.8
  local b = ctlGame({ lat = atc.roadLat + math.cos(r) * 10 / mLat,
                      lon = atc.roadLon + math.sin(r) * 10 / (mLat * math.cos(math.rad(atc.roadLat))) })
  if not b then return false, 'no world to place it in' end
  local dx, dy = b.x - a.x, b.y - a.y
  local l = math.sqrt(dx * dx + dy * dy)
  if l < 1e-6 then return false, 'no bearing' end
  dx, dy = dx / l, dy / l
  if dx * (sp.x - a.x) + dy * (sp.y - a.y) < 0 then dx, dy = -dx, -dy end
  local z = groundNear(a.x, a.y, p.z)
  M.placeCar(veh, { x = a.x, y = a.y, z = z + 1.0 }, { x = dx, y = dy, z = 0 })
  atcRoadPlaced = far and { stageId = stage.id, lat = atc.roadLat, lon = atc.roadLon } or nil
  return true, 'on the matched ATC road point'
end

-- A reset by the player (the game's trackVehReset hook, from main.lua: once a press of reset, recover or the radial
-- menu's reset, as the game's own modes count them; not onVehicleResetted, which a held recover (the rewind) fires
-- when pressed and again when let go: two resets for one, in game 2026-11-13): the player's car reset during the
-- timed stage costs RESET_PENALTY_S each (setting resetPenalty), counted in the result. Not one heard again within
-- RESET_DEBOUNCE_S, nor one just after the world's origin moved (BeamNG.Earth moving the car is not the player's).
function M.onReset(vid, costS)
  if not (run and run.state == 'running') then return false end
  -- (costS: Back on the road, whose move (recoverTo) has told the board already)
  if run.online and not costS then pcall(online.runReset, run.online, run.clock) end
  if run.inRally and not run.casual then
    -- (the game's own recovery is blocked during a Realistic rally, rallyRun.lua; one that still got through -- the radial
    -- menu, quick access: they send no vehicle id -- is the rally's. Not another car's, nor BeamNG.Earth moving it.)
    local _, veh = carPos()
    local okI, id = pcall(function() return veh and veh:getID() end)
    if okI and id ~= nil and vid ~= nil and id ~= vid then return false end
    local t = run.realT or 0
    if earth.rebasing() or (run.movedAt and t - run.movedAt < M.RESET_AFTER_MOVE_S) then return false end
    if run.resetAt and t - run.resetAt < M.RESET_DEBOUNCE_S then return false end
    run.resetAt = t
    if M.onRallyReset then pcall(M.onRallyReset) end
    return false
  end
  if settings.get('resetPenalty') == false then return false end
  local _, veh = carPos()
  if not veh then return false end
  local okI, id = pcall(function() return veh:getID() end)
  if okI and id ~= nil and vid ~= nil and id ~= vid then return false end
  local t = run.realT or 0
  if earth.rebasing() or (run.movedAt and t - run.movedAt < M.RESET_AFTER_MOVE_S) then return false end
  if run.resetAt and t - run.resetAt < M.RESET_DEBOUNCE_S then return false end
  run.resetAt = t
  local cost = costS or M.RESET_PENALTY_S
  run.resets = (run.resets or 0) + 1
  run.resetPenS = (run.resetPenS or 0) + cost
  say(string.format('%d reset%s on this stage.', run.resets, run.resets == 1 and '' or 's'), 3, 'warning',
    string.format('%s: +%d s', costS and 'Back on the road' or 'Reset', cost))
  return true
end

-- Recovery, as rally games have it (the player's ask, 2026-11-13): the car moved as the game's own radial-menu "flip
-- upright" moves it (spawn.safeTeleport, the damage kept), not reset or rewound.
-- repair: the car set down mended as well (the game's own reset does that: resetVehicle = true), for a single stage
-- and a Casual rally (the owner, 2026-11-26: "Both resets should take me back to the stage road, and they should fix
-- my car"). The damage-keeping wrap (M.keepDamage) is taken off first, or it would turn the repair back into a move.
local function recoverTo(veh, pos, dir, repair)
  if run and run.online and run.state == 'running' then pcall(online.runReset, run.online, run.clock) end
  local sp = rawget(_G, 'spawn')
  local l = math.sqrt(dir.x * dir.x + dir.y * dir.y)
  if l < 1e-6 then return false end
  local d = vec3(dir.x / l, dir.y / l, 0)
  if repair then M.keepDamage(false) end
  if sp and sp.safeTeleport then
    local ok = pcall(sp.safeTeleport, veh, vec3(pos.x, pos.y, pos.z), quatFromDir(d), nil, nil, nil, nil, repair == true)
    if ok then M.resetCameraSoon() return true end
  end
  return M.placeCar(veh, pos, d)
end

-- Back on the road: the car on the stage line where it had got to, facing on along the stage. A reset (RESET_PENALTY_S
-- on the timed stage, setting resetPenalty). On the way to the start and the stop control too (no penalty there).
-- opts.repair: the car mended as well (recoverTo).
function M.backOnRoad(opts)
  if not (run and run.line and (run.state == 'toAtc' or run.state == 'toStart' or run.state == 'running'
    or run.state == 'toStop')) then
    say('Back on the road: during a stage only.', 3, 'info')
    return false
  end
  local p, veh = carPos()
  if not p then return false end
  local along = run.along or select(1, progress(p))
  local dir, at = aheadDir(run.line, run.cum, along)
  local pos = { x = at.x, y = at.y }
  pos.z = groundNear(pos.x, pos.y, at.z or p.z) + M.RECOVER_UP_M
  if not recoverTo(veh, pos, dir, opts and opts.repair) then return false end
  -- (BACK_ON_ROAD_PENALTY_S on the timed stage; a Casual rally's too, a Realistic rally's stage asks Recover? instead)
  if run.state == 'running' and (not run.inRally or run.casual) then M.onReset(nil, M.BACK_ON_ROAD_PENALTY_S) end
  run.offRoute, run.backBearing = false, nil
  return true
end

-- A single stage (not a pass of a full rally) under way on its road: the game's own reset is Back on the road then,
-- the car mended (main.lua resetWrapSync).
function M.singleStageLive()
  return run ~= nil and not run.inRally and run.line ~= nil and (run.state == 'toAtc' or run.state == 'toStart'
    or run.state == 'waitStart' or run.state == 'running' or run.state == 'toStop')
end

-- (1.7.0) A full rally's transit: the game's own recovery is blocked, so the rally's key puts the car back on the
-- nearest road the road map knows, facing along it the way the car faced. Returns true when moved.
M.TRANSIT_RECOVER_M = 150
function M.recoverToRoad()
  local p, veh = carPos()
  if not p then return false end
  local okD, d = pcall(function() return veh:getDirectionVector() end)
  local dir = (okD and d) and { x = d.x, y = d.y } or { x = 0, y = 1 }
  local spot = props.roadAt(p.x, p.y, dir, M.TRANSIT_RECOVER_M)
  if not spot then return false end
  local pos = { x = spot.x, y = spot.y }
  pos.z = groundNear(pos.x, pos.y, spot.z or p.z) + M.RECOVER_UP_M
  return recoverTo(veh, pos, { x = spot.dx, y = spot.dy })
end

-- (1.7.0, the developer panel: testing long rallies, #29) The car moved on the stage line to `beforeM` before the
-- flying finish, the timing carrying on from there. Returns true when moved.
function M.debugJump(beforeM)
  if not (run and run.line and run.state == 'running' and run.finishM) then return false end
  run.online = nil          -- (a run jumped to its end is not sent to the online board)
  local _, veh = carPos()
  if not veh then return false end
  local along = math.max(run.startM or 0, run.finishM - (beforeM or 500))
  local dir, at = aheadDir(run.line, run.cum, along)
  local pos = { x = at.x, y = at.y }
  pos.z = groundNear(pos.x, pos.y, at.z or 0) + M.RECOVER_UP_M
  run.prevAlong, run.along = along, along
  log('I', logTag, string.format('developer: jumped to %.0f m before the finish', run.finishM - along))
  return recoverTo(veh, pos, dir)
end

-- Flip upright: the car turned back onto its wheels where it is, facing the way it faced. No penalty: it gains
-- nothing (the time lost on its roof is the cost), as a push back over by the marshals.
function M.flipUpright()
  local p, veh = carPos()
  if not p then return false end
  local okD, d = pcall(function() return veh:getDirectionVector() end)
  if not (okD and d) then return false end
  local pos = { x = p.x, y = p.y }
  pos.z = groundNear(pos.x, pos.y, p.z) + M.RECOVER_UP_M
  if not recoverTo(veh, pos, { x = d.x, y = d.y }) then return false end
  pcall(extensions.hook, 'onVehicleFlippedUpright', veh:getID())
  return true
end

-- What the screen shows now: the game's rally apps' stream and ours (hudFrame.lua). main.lua queues them.
-- Returns rallyLoop (nil: leave that stream alone, the game's own rally mode is running), earthRally.
-- (1.6.1: BeamNG.Earth's place, banner and loading asked for at most EARTH_ASK_S apart, not on every HUD message --
-- each builds tables in BeamNG.Earth -- and the constants given as one table, not a new one each time)
M.EARTH_ASK_S = 0.5
local uiClock = rawget(os, 'clockhp') or os.clock
local earthAsked, earthAt, earthRun = nil, -math.huge, nil
local uiConsts = {}
-- (main.lua: our finish card's pause request in, menuPause.cardHeld)
M.cardPaused = function() return false end
local function cardPaused()
  local ok, on = pcall(M.cardPaused)
  return ok and on == true
end
function M.uiFrame()
  local t = uiClock()
  -- (asked afresh for a new run, so a new run never opens on the last one's place or banner)
  if not earthAsked or earthRun ~= run or t - earthAt >= M.EARTH_ASK_S or t < earthAt then
    earthAsked, earthAt, earthRun = { place = earth.place(), banner = earth.earthBanner(), loading = earth.loading() },
      t, run
  end
  -- (one table, its values read each time: a constant changed at run time still reaches the HUD)
  local c = uiConsts
  c.stoppedMs, c.startZoneBeforeM, c.stopRadiusM = M.STOPPED_MS, M.START_ZONE_BEFORE_M, M.STOP_CONTROL_RADIUS_M
  c.jumpStartS, c.resetS, c.missedAtcS = M.JUMP_START_PENALTY_S, M.RESET_PENALTY_S, M.MISSED_TC_PENALTY_S
  local rl, ours = hudFrame.build(run, {
    now = M.clock() or 0, speed = run and speed() or 0, canSkip = M.canSkip(), units = settings.get('units'),
    uiHidden = M.uiHidden, place = earthAsked.place, earthBanner = earthAsked.banner, loading = earthAsked.loading,
    approach = M.approachInfo() or (M.transitSource and M.transitSource()) or nil,
    rally = M.rallyOn and M.rallyOn() or nil,
    -- (#58, #69: a rally's question with no stage under way -- "Load the stage?", Recover? on a transit)
    rallyAsk = M.askSource and M.askSource() or nil,
    -- (the rally-loop plan, interface 4: a timed road section's due time, rallyRun.transitDue)
    rallyTransit = M.transitDueSource and M.transitDueSource() or nil,
    noRallyLoop = extensions and extensions.isExtensionLoaded and extensions.isExtensionLoaded('gameplay_rallyLoop')
      or false,
    c = uiConsts,
  })
  -- (#62: the results card is modal only while the game is paused under it -- the finish card's own pause, held only
  -- with a stop control; a question's card always has one)
  if ours and ours.show and cardPaused() then ours.show.cardPaused = true end
  return rl, ours
end

-- (main.lua's sendStreams, 1.6.1: what the streams show now, as hudFrame.streamKeys's two strings; `slow` is
-- M.uiSlow's sample, taken a few times a second because it asks BeamNG.Earth for the car's pose)
local keyCtx = {}
function M.uiSlow()
  local s = run and run.state
  return { stopped = (s == 'toStart' or s == 'toStop') and speed() < M.STOPPED_MS or nil,
           canSkip = s == 'waitStart' and M.canSkip() or nil }
end
function M.uiKeys(slow)
  keyCtx.now, keyCtx.uiHidden, keyCtx.units = M.clock() or 0, M.uiHidden, settings.get('units')
  keyCtx.stopped, keyCtx.canSkip = slow and slow.stopped, slow and slow.canSkip
  keyCtx.stopRadiusM = M.STOP_CONTROL_RADIUS_M
  keyCtx.approach = M.approachInfo()
  local kr, kh = hudFrame.streamKeys(run, keyCtx)
  return kr, kh .. '|' .. tostring(M.askKey and M.askKey() or '') .. '|' .. tostring(cardPaused()) .. '|' ..
    hudFrame.transitKey(M.transitDueSource and M.transitDueSource() or nil)
end

-- The results card's buttons: 'next' (the rally's next stage), 'retry' (this one again), 'menu' / 'close' (the card
-- closed; main.lua opens the menu). Returns ok, why.
function M.resultsAction(what)
  if not run then return false, 'no run' end
  local ev, st = run.event, run.stage
  if what == 'next' then
    local nx = run.nextStage
    if not nx then return false, 'this was the last stage' end
    for _, s in ipairs(ev.stages or {}) do
      if s.id == nx.id then return M.start(ev, s) end
    end
    return false, 'the next stage is not in the rally'
  elseif what == 'retry' then
    return M.start(ev, st)
  end
  M.closeResults()
  return true
end

function M.formatTime(s)
  if not s then return '--:--.-' end
  local m = math.floor(s / 60)
  return string.format('%d:%04.1f', m, s - m * 60)
end

-- The HUD's line while a Route to start is armed (1.6.2): nil, or { name, distM } -- the armed stage's name and the
-- car's straight-line distance to where it gets ready (its ATC, its start with none). Read-only; the distance is
-- asked of BeamNG.Earth at most APPROACH_POLL_S apart (the HUD reads this every frame), and is nil until it says.
local apInfo, apFor, apAt = nil, nil, -math.huge
function M.approachInfo()
  local a = approach
  if not a then apInfo, apFor = nil, nil return nil end
  local t = uiClock()
  if apFor ~= a or t - apAt >= M.APPROACH_POLL_S or t < apAt then
    apFor, apAt = a, t
    local p = earth.pose()
    local d = (p and p.lat) and geo.metres(p.lat, p.lon, a.lat, a.lon) or nil
    -- (#67: near the time control, the line says to stop at its board: only a stop there loads the stage)
    apInfo = { name = a.title or (a.stage and a.stage.name) or '', rally = a.rally or nil, distM = d,
      stop = (a.atBoard and d and d <= M.STOP_HINT_M) and "Stop at the time control's red board" or nil }
  end
  return apInfo
end

return M
