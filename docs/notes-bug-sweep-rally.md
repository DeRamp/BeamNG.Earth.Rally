# Bug sweep: full rally, transits, sky (B17-B23, I64)

Branch `fix/sweep-rally`, built on 1.10.4-alpha. One line per item; the owner's drive is the real check.

- **17** (#45, #70) The road-map approach point (`rallyRun.approachVia`) and the straight-line one before the road map is in (`straightVia`, notes-rally-loop 5) were already built; now also looked for on the way in at a start with no ATC, and down to 120 m from the control (`APPROACH_VIA_NEAR_M`, was 300 m: the official BeamNG.Earth only has the roads near the car). `rallyRun.lua`.
- **18** The player putting BeamNG.Earth's time in Manual mid-rally is left there (not put back in Real) and kept at the end; back in Real, the rally clock again. The player's sky and weather from before the rally are also kept in the settings file (hidden `sceneKept`), so a full Lua reload no longer gives back the rally's hour as theirs. A time changed in the game's own menus is still put back within 30 s by BeamNG.Earth itself (its server clock), not by us. `earthAdapter.lua`, `settings.lua`, `rallyRun.lua` (forgotten at a new rally).
- **19** The rally's date and zone offset written on the sky's TimeOfDay right after each of BeamNG.Earth's syncs (`sky.sync` wrapped while ours is set, unwrapped at give-back): `setServerClock` takes only the hour. `earthAdapter.lua`, `rallyRun.lua` (setWorld passes `date`).
- **20** The real weather reports that come in while ours is on are kept (`weather.onWeather` wrapped), so the give-back hands back the latest, not the one from the rally's start. BeamNG.Earth has no way to ask its server for a report. `earthAdapter.lua`.
- **21** Continue on the rally already under way is refused while its stages are got ready (no second prep beside the running auto recce). `rallyRun.lua`.
- **22** An area add that timed out: BeamNG.Earth's area list is looked in for that name at once and at the next Download (book entry `timedOut`), and that area followed instead of a second one. `main.lua`, `earthAdapter.areaNamed`.
- **23** Stop during rally prep asks first ("Stop? Stages with no line are held out of the rally.", Stop / Cancel), on the time card, the banner, the stage row and the stage page; Cut kept. A single stage's Stop is unchanged. `EarthRallyFull.vue`, `EarthRally.vue`.
- **I64** Every call into `beamngEarth_sky` / `beamngEarth_weather` (setServerClock, serverClock, setPreset, preset, PRESETS, sync, onWeather) is checked or pcall'd; a failure logs one line per hook. `earthAdapter.lua`.

In-game checks: the sun on a February rally (sunset time), Manual mid-rally, Ctrl+L mid-rally in Manual, weather right after the rally ends, an ATC approached from the far side, Stop's question with a controller.
