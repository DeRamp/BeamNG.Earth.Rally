-- (plan G) Weather on Drive stage: the pick (hidden setting stageWeather), Rally day from the pass the stage page
-- shows, BeamNG.Earth's presets, set through earthAdapter.setScene with no clock and given back only when it set it.
local T = dofile(TESTS .. '/testlib.lua')
function log() end

-- a BeamNG.Earth with the two hooks (as earthAdapter checks them)
local preset, clock = nil, nil
beamngEarth_sky = { setServerClock = function(c) clock = c return c end, serverClock = function() return clock end }
-- (as BeamNG.Earth's weather.lua: setPreset(nil) keeps the preset's message as lastMsg until a real one comes;
--  onWeather takes a real message only with no preset set)
local lastMsg = { code = 1, real = true, utcOffsetS = 28800, lat = -34, lon = 116 }
beamngEarth_weather = {
  PRESETS = { clear = { code = 0 }, rain = { code = 63 }, fog = { code = 45 } },
  setPreset = function(n)
    local m = n and beamngEarth_weather.PRESETS[n] or nil
    preset = m and n or nil
    if m then lastMsg = m end
    return m ~= nil
  end,
  preset = function() return preset end,
  current = function() return lastMsg end,
  onWeather = function(m) if not preset then lastMsg = m end end,
}

local settings = require('earthRally/settings')
settings.reset()
local sw = require('earthRally/stageWeather')
local e = { id = 'ev', itinerary = { { ss = 'SS1', weather = { code = 61, tempC = 9 } }, { ss = 'SS5' } } }
local stage = { id = 'quarry' }

T.check(sw.pick() == 'current', 'the default: Current')
T.check(sw.apply(e, stage) == false and preset == nil and clock == nil, 'Current: nothing set')

-- Rally day: the shown pass's stored weather
T.check(sw.pagePass('ev', 'quarry', { board = { pass = 'SS1' } }) == 'SS1', 'the leaderboard\'s pass is the page\'s')
settings.set('stageWeather', 'rallyday')
T.check(sw.apply(e, stage) and preset == 'earthrally' and beamngEarth_weather.PRESETS.earthrally.code == 61
  and clock == nil, 'Rally day: that pass\'s weather, no clock')
T.check(sw.giveBack() and preset == nil and beamngEarth_weather.PRESETS.earthrally == nil, 'given back')
T.check(lastMsg.real == true and lastMsg.code == 1, 'the real weather back at once, not at the next real message')
T.check(lastMsg.utcOffsetS == nil and lastMsg.lat == nil, 'handed back without its time zone and place')
-- a preset's message left as current is never kept as the real one
lastMsg = { code = 95, preset = 'storm' }
settings.set('stageWeather', 'rallyday')
sw.apply(e, stage)
T.check(beamngEarth_weather.PRESETS.earthrally.earthRallyReal == nil, 'a preset message is not the real weather')
sw.giveBack()
lastMsg = { code = 1, real = true }
T.check(sw.giveBack() == false, 'given back once')
-- a pass with none stored: as Current
sw.pagePass('ev', 'quarry', { board = { pass = 'SS5' } })
T.check(sw.apply(e, stage) == false and preset == nil, 'Rally day on a pass with none: nothing set')
-- no board, one pass: that pass
T.check(sw.pagePass('ev', 'quarry', { passes = { { ss = 'SS1' } } }) == 'SS1', 'no board, one pass: that one')

-- a preset, copied into our own entry
settings.set('stageWeather', 'fog')
T.check(sw.apply(e, stage) and preset == 'earthrally' and beamngEarth_weather.PRESETS.earthrally.code == 45,
  'Fog: BeamNG.Earth\'s preset, as ours')
T.check(beamngEarth_weather.PRESETS.earthrally ~= beamngEarth_weather.PRESETS.fog, 'a copy, not their table')
-- set again over ours (a restart): the real weather kept from before the first
settings.set('stageWeather', 'clear')
T.check(sw.apply(e, stage) and beamngEarth_weather.PRESETS.earthrally.code == 0
  and beamngEarth_weather.PRESETS.earthrally.earthRallyReal.real == true, 'set again: the real weather still kept')
T.check(table.concat(sw.presets(), ' ') == 'clear rain fog', 'the row offers only the presets this BeamNG.Earth has')
settings.set('stageWeather', 'fog')
-- a preset this BeamNG.Earth lacks: nothing
settings.set('stageWeather', 'snow')
T.check(sw.apply(e, stage) == false and preset == nil, 'a preset not there: the last given back, nothing set')

-- a server's weather (BeamMP) is left alone
preset = 'storm'
settings.set('stageWeather', 'rain')
T.check(sw.apply(e, stage) == false and preset == 'storm', 'someone else\'s weather: left')
preset = nil

-- a rally under way owns it: not cleared by a run's tidy
T.check(sw.apply(e, stage) and sw.isOn(), 'Rain set')
package.loaded['earthRally/rallyRun'] = { active = function() return { pos = 1, order = { {} } } end }
T.check(sw.giveBack() == false and preset == 'earthrally' and not sw.isOn(), 'a rally running: its weather left')
-- a finished rally kept until quit is not under way: given back
T.check(sw.apply(e, stage), 'Rain set again')
package.loaded['earthRally/rallyRun'] = { active = function() return { done = true, pos = 1, order = {} } end }
T.check(sw.giveBack() and preset == nil, 'a finished rally: given back')
package.loaded['earthRally/rallyRun'] = nil

-- Rally day with no page shown since a reload: the pass the page would show
sw._reset()
package.loaded['earthRally/menu'] = { stage = function() return { board = { pass = 'SS1' } } end }
settings.set('stageWeather', 'rallyday')
T.check(sw.apply(e, stage) and beamngEarth_weather.PRESETS.earthrally.code == 61, 'Rally day, page never opened: SS1')
sw.giveBack()
package.loaded['earthRally/menu'] = nil

-- an unknown saved value reads as Current
sw._reset()
T.check(settings.set('stageWeather', 'hail').ok == false, 'not a pick: refused')

-- (notes-rally-loop 1) BeamNG.Earth in Manual: put in Real while ours is set, the player's mode (and time) back after
do
  local skyMode, wxMode, todSet, fog, gw = 'manual', 'manual', nil, 0.001, { 1, 0 }
  beamngEarth_sky.getMode = function() return skyMode end
  beamngEarth_sky.setMode = function(m) skyMode = m end
  beamngEarth_weather.getMode = function() return wxMode end
  beamngEarth_weather.setMode = function(m) wxMode = m end
  core_environment = { getTimeOfDay = function() return { time = 0.25, play = false } end,
    setTimeOfDay = function(t) todSet = t end, getFogDensity = function() return fog end,
    setFogDensity = function(v) fog = v end, getGroundWind = function() return { x = gw[1], y = gw[2], z = 0 } end,
    setGroundWind = function(x, y) gw = { x, y } end }
  local ea = require('earthRally/earthAdapter')
  T.check(ea.setScene({ hours = 17 }, { code = 63 }) and skyMode == 'real' and wxMode == 'real',
    'Manual: sky and weather in Real while ours is set')
  T.check(ea.setScene({ hours = 18 }, { code = 0 }) and clock.earthRallyMode == 'manual'
    and beamngEarth_weather.PRESETS.earthrally.earthRallyMode == 'manual', 'set again: the Manual kept, not our Real')
  fog, gw = 0.05, { 0, 6 }   -- (the stage's fog and wind, written by BeamNG.Earth in Real)
  T.check(ea.clearScene() and skyMode == 'manual' and wxMode == 'manual' and todSet and todSet.time == 0.25,
    "given back: Manual again, the player's time of day back")
  T.check(fog == 0.001 and gw[1] == 1 and gw[2] == 0,
    "given back: the player's own fog and wind back (" .. tostring(fog) .. ')')
  skyMode, wxMode, todSet = 'real', 'real', nil
  ea.setScene({ hours = 17 }, { code = 63 })
  ea.clearScene()
  T.check(skyMode == 'real' and wxMode == 'real' and todSet == nil, 'Real: left Real, the time not touched')
  core_environment = nil
end

-- (bug sweep 18-20, I64) the rally's clock: the player's Manual respected, a Lua reload's, the date, fresh real weather
do
  local ea = require('earthRally/earthAdapter')
  local skyMode, wxMode, todSet = 'manual', 'real', nil
  local todNow = { time = 0.25, play = false }
  beamngEarth_sky.getMode = function() return skyMode end
  beamngEarth_sky.setMode = function(m) skyMode = m end
  beamngEarth_weather.getMode = function() return wxMode end
  beamngEarth_weather.setMode = function(m) wxMode = m end
  core_environment = { getTimeOfDay = function() return todNow end, setTimeOfDay = function(t) todSet = t end }
  -- 18b: set from Manual, then a full Lua reload (BeamNG.Earth's clock table gone, its saved Manual back, the sky
  -- showing the rally's hour): the player's own time still the one given back
  ea.forgetScene()
  T.check(ea.setScene({ hours = 17 }, nil) and skyMode == 'real', 'from Manual: Real while ours')
  clock, skyMode, todNow = nil, 'manual', { time = 0.71, play = false }
  T.check(ea.setScene({ hours = 18 }, nil) and clock.earthRallyTod and clock.earthRallyTod.time == 0.25,
    'after a Lua reload: the time from before the rally kept, not the rally hour on the sky')
  T.check(ea.clearScene() and skyMode == 'manual' and todSet and todSet.time == 0.25, 'given back: the player\'s time')
  T.check(require('earthRally/settings').get('sceneKept') == false, 'given back: nothing kept any more')
  -- 18a: the player puts BeamNG.Earth's time in Manual mid-rally: left there, now and at the end
  skyMode, todSet = 'real', nil
  ea.setScene({ hours = 9 }, nil)
  local c1 = clock
  skyMode = 'manual'
  T.check(ea.setScene({ hours = 10 }, nil) and skyMode == 'manual' and clock == c1,
    'the player took the time: not put back in Real, the clock not set again')
  T.check(ea.clearScene() and skyMode == 'manual' and todSet == nil, 'given back: their Manual time left as it is')
  -- ... and put back in Real: ours again, Real at the end
  skyMode = 'real'
  ea.setScene({ hours = 9 }, nil)
  skyMode = 'manual'
  ea.setScene({ hours = 10 }, nil)
  skyMode = 'real'
  T.check(ea.setScene({ hours = 11 }, nil) and clock ~= c1 and clock.hours == 11, 'back in Real: the rally clock again')
  ea.clearScene()
  T.check(skyMode == 'real', 'given back: Real, as the player last had it')
  -- 19: the rally's date written after each of BeamNG.Earth's syncs
  local tod = { year = 2026, month = 11, day = 26, utcOffset = 8 }
  local syncs = 0
  scenetree = { findClassObjects = function() return { 'tod' } end, findObject = function() return tod end }
  beamngEarth_sky.sync = function() syncs = syncs + 1 tod.year, tod.month, tod.day, tod.utcOffset = 2026, 11, 26, 8 end
  local origSync = beamngEarth_sky.sync
  ea.setScene({ hours = 18, date = { year = 2026, month = 2, day = 6, utcOffset = -5 } }, nil)
  beamngEarth_sky.sync()
  T.check(syncs == 1 and tod.year == 2026 and tod.month == 2 and tod.day == 6 and tod.utcOffset == -5,
    'the sky synced: the rally\'s date and offset on it')
  ea.setScene({ hours = 19, date = { year = 2026, month = 2, day = 7, utcOffset = -5 } }, nil)
  beamngEarth_sky.sync()
  T.check(syncs == 2 and tod.day == 7, 'set again: wrapped once, the new day')
  ea.clearScene()
  T.check(beamngEarth_sky.sync == origSync, 'given back: the sky\'s own sync again')
  beamngEarth_sky.sync()
  T.check(tod.month == 11, 'given back: today\'s date')
  scenetree, beamngEarth_sky.sync = nil, nil
  -- 20: a real report while ours is on is the one handed back
  preset, lastMsg = nil, { code = 1, real = true }
  ea.setScene(nil, { code = 63 })
  beamngEarth_weather.onWeather({ code = 3, real = true, fresh = true })
  ea.clearScene()
  T.check(preset == nil and lastMsg.fresh == true, 'given back: the latest real report, not the one from the start')
  T.check(beamngEarth_weather.onWeather ~= nil and beamngEarth_weather.earthRallyOnWeather == nil, 'onWeather unwrapped')
  core_environment = nil
end

-- (I64) a hook renamed or broken by an update: no error, false and why
do
  local ea = require('earthRally/earthAdapter')
  local keepSet = beamngEarth_weather.setPreset
  beamngEarth_weather.setPreset = function() error('renamed inside') end
  local ok, set, why = pcall(ea.setScene, nil, { code = 63 })
  T.check(ok and set == false and tostring(why):find('setPreset'), 'setPreset erroring: false, no error')
  beamngEarth_weather.setPreset = keepSet
  local keepClock = beamngEarth_sky.setServerClock
  beamngEarth_sky.setServerClock = nil
  ok, set = pcall(ea.setScene, { hours = 10 }, nil)
  T.check(ok and set == false, 'setServerClock missing: false, no error')
  beamngEarth_sky.setServerClock = keepClock
  local keepP = beamngEarth_weather.PRESETS
  beamngEarth_weather.PRESETS = nil
  ok = pcall(ea.clearScene)
  T.check(ok, 'PRESETS missing: clearScene does not error')
  beamngEarth_weather.PRESETS = keepP
  beamngEarth_weather.preset = function() error('broken') end
  ok = pcall(ea.clearScene)
  T.check(ok, 'preset() erroring: clearScene does not error')
  beamngEarth_weather.preset = function() return preset end
end

T.done('test_stage_weather')
