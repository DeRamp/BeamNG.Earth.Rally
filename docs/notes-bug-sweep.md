# Bug sweep notes

Built on 1.10.4-alpha (`1.10.4-alpha+bugsweep`, branch `fix/bug-sweep`). Items from `docs/plan-bug-sweep.md`; six fix
branches merged (`fix/sweep-tools`, `-resets`, `-notes`, `-place`, `-rally`, `-recce`). Offline tests only: the
owner's drive is the real check.

## Resets, penalties, transits (fix/sweep-resets)

- A1: the game's reset (R, pads, wheels, radial menu) is no longer blocked on a live stage or in a rally; `resetGameplay` is wrapped then and does our recovery (Back on the road + repair; the rally's recovery key). D-pad right acts once. Files: main.lua, rallyRun.lua (reset_physics out of BLOCKED), earthRally.json.
- A2: stage reset +5 s (RESET_PENALTY_S 15 -> 5), flip free. Files: runner.lua, settings.lua, hudFrame.lua, earthRally.json.
- A3: rally road section: recovery +60 s, flip +10 s, kept in R.road (`rec<n>`); Casual recovery still repairs. Realistic transit still asks Recover?. Files: rallyRun.lua, main.lua (flipUpright), EarthRallyFull.vue.
- A4: skip transit to a service sets the car down on the road facing in (from where it was). Files: rallyRun.lua (goToStop, faceIntoStop).
- A15: Go to start's `facing` and `playtest` cleared at level end (playtest kept if it asked for that level), mod off and unload. Files: main.lua.
- A16: teleport to the start fails: moveHandle and online run token released. Files: runner.lua.

## Pacenotes, co-driver (fix/sweep-notes)

Items from `docs/plan-bug-sweep.md`. One line each. Call count not reduced (the owner: every 6°+ bend called).

- **C24 (#65), fixed:** after a world shift mid-run the co-driver's notes are rebuilt from the stage line in the new frame and loaded again (`runner.rebuildNotes`, `rallyAdapter.reload`: resynced from the car, notes on/off and the opening distance kept). Done the first frame BeamNG.Earth is not rebasing. `test_run` checks a note lands on the same ground. Needs a drive across a real shift (a stage wider than ~26 km, or the origin move refused).
- **C26, fixed:** a stepped descent or climb (two hills the same way, a step under `pacenotes.HILL_JOIN_M` 150 m between them, the road still going their way) is one hill, so one "down". Pacenote check: summary unchanged; on the owner's stages 4 of 7 close "down" pairs gone, 2 "up" pairs merged, no note added or removed. Left: "tightens down" then "down" 74 m on (Dayton), and a down, crest, down at Kuhnle: separate rules or real separate descents.
- **C27, not changed:** the rule is not clear. The pro's own notes leave 4 of their 6 flagged crest cases apart at 100 m+ too, and joining a crest to a corner 100 m+ on (beyond `CREST_HIDDEN_M`) would say "crest three left" for a corner seconds away. Now 8 such cases on the owner's stages (was 13).
- **C29, fixed in code, not seen in game:** the voice button and its list items took Enter as a keydown and as the navigation's click, so the list opened and shut at once; one press is now taken once (300 ms). The open list now sits in its row and pushes the rows below down instead of covering them. Check with a controller.
- **J65, reduced:** after GO the start clock is fed twice a second, not every frame (it counts on by itself); the start line's ends are worked out once per stage line, not every frame; the layout check makes no closure each second; at GO the opening distance is not worked out again when it is still on the note. The game's own co-driver engine at GO is the game's and is left.

## Placing the car (fix/sweep-place)

Branch `fix/sweep-place`. Undriven: offline tests only (`tests/test_run.lua`, "A6"-"A13" checks).

- **A6** Done. A car kept on the ATC's road past its board, short of the start, is marked `pastAtc`; driving on to the line is then no missed control and no 60 s penalty, a start time given there. Back in the ATC zone clears it. `runner.lua` (onAtcRoad, stepPlace, stepToAtc, stepToStart).
- **A7** Done. faceStage remembers where it put the car; Run stage sets a car still there down properly instead of keeping it as "driven there". A stage loaded as the car drove up still keeps it. `runner.lua` (markPlaced, takePlaced, faceStage, stepPlace).
- **A8** Done. A car on the line far into the stage but on the ATC's own road (150 m before the board to short of the start zone) is on its way in: kept, not set down. Cost: a hairpin leg within 8 m of that road is kept too. `runner.lua` stepPlace.
- **A9** Done. Go to start lands at the arrival point (the ATC when the stage has one) and faceAtc sets the car down 40 m before the board; Recce still goes to the start. `main.lua` (doAction goStart, facing tick).
- **A10** Done. `runner.stageAtc`: an ATC within 20 m of the map line, past the start by more than 12 m (and no more than twice its straight distance) is left out; the stage runs from its start. Used by start, arrivalPoint, controlProps. In the owner's data it catches Overmountain "Wasp" (ATC 16 m along, 15.6 m off): check in game. `runner.lua`.
- **A11** Not done, not a bug as described. The auto recce downloads only the roads layer, widened by BeamNG.Earth by two map cells (3.5-5 km) each side, so an ATC within 1.5 km of the start is already inside it. The 120 s wait is the world build after the teleport, which no corridor controls.
- **A12** Done. faceAtc turns toward the start on the stage's line on the roads (events.timedSpan, as stepPlace), given the event id. Also fixed: the auto recce landing called faceAtc(stage, eventId), and since 1.10.3 the id was taken for the distance back, so faceAtc raised and every landing fell back on the matched file. `runner.lua` faceAtc. faceAtcFrom still turns toward the organisers' start (no event id there).
- **A13** Done. The ATC check-in arms on entering the zone: a car inside it when the run turns to the ATC must leave first (not behind the time control card, not a stage loaded as the car drove up). The 15 m set-down stays: teleported cars land on the raw point, off the road. `runner.lua` stepToAtc.
- **A14** Not done, no code cause found. The owner's matched Weaver Bend line follows the road from the flying finish to the stop control (456 m, no gaps, no fold-backs). Past the stop the run's line is the 300 m straight run-out (geo.extend in runner.project). A script driver that overran the stop would leave the road there. Players drive the road, so no change.

## Full rally, transits, sky (fix/sweep-rally)

Branch `fix/sweep-rally`, built on 1.10.4-alpha. One line per item; the owner's drive is the real check.

- **17** (#45, #70) The road-map approach point (`rallyRun.approachVia`) and the straight-line one before the road map is in (`straightVia`, notes-rally-loop 5) were already built; now also looked for on the way in at a start with no ATC, and down to 120 m from the control (`APPROACH_VIA_NEAR_M`, was 300 m: the official BeamNG.Earth only has the roads near the car). `rallyRun.lua`.
- **18** The player putting BeamNG.Earth's time in Manual mid-rally is left there (not put back in Real) and kept at the end; back in Real, the rally clock again. The player's sky and weather from before the rally are also kept in the settings file (hidden `sceneKept`), so a full Lua reload no longer gives back the rally's hour as theirs. A time changed in the game's own menus is still put back within 30 s by BeamNG.Earth itself (its server clock), not by us. `earthAdapter.lua`, `settings.lua`, `rallyRun.lua` (forgotten at a new rally).
- **19** The rally's date and zone offset written on the sky's TimeOfDay right after each of BeamNG.Earth's syncs (`sky.sync` wrapped while ours is set, unwrapped at give-back): `setServerClock` takes only the hour. `earthAdapter.lua`, `rallyRun.lua` (setWorld passes `date`).
- **20** The real weather reports that come in while ours is on are kept (`weather.onWeather` wrapped), so the give-back hands back the latest, not the one from the rally's start. BeamNG.Earth has no way to ask its server for a report. `earthAdapter.lua`.
- **21** Continue on the rally already under way is refused while its stages are got ready (no second prep beside the running auto recce). `rallyRun.lua`.
- **22** An area add that timed out: BeamNG.Earth's area list is looked in for that name at once and at the next Download (book entry `timedOut`), and that area followed instead of a second one. `main.lua`, `earthAdapter.areaNamed`.
- **23** Stop during rally prep asks first ("Stop? Stages with no line are held out of the rally.", Stop / Cancel), on the time card, the banner, the stage row and the stage page; Cut kept. A single stage's Stop is unchanged. `EarthRallyFull.vue`, `EarthRally.vue`.
- **I64** Every call into `beamngEarth_sky` / `beamngEarth_weather` (setServerClock, serverClock, setPreset, preset, PRESETS, sync, onWeather) is checked or pcall'd; a failure logs one line per hook. `earthAdapter.lua`.


## Auto recce, menus, online, dressing (fix/sweep-recce)

One line per item from `docs/plan-bug-sweep.md`.

- H60: a submit with no answer in 20 s is now kept (`timedOut`) and sent again every 30 s while connected; the board refuses a token used twice (worker 409 "this run was sent already"), which a resend takes as sent. Test: test_online.
- D35: a waiting stage whose look-ahead download runs shows "N km · Downloading the map · x of y" in its row's small line (main.uiRallyCard adds `ahead`, EarthRallyFull.vue prepDetail). Test: test_run.
- D36: faceAtcFrom now sets the car on a matched ATC road point 15 m or more from the board too (it was left on the raw, off-road point); the spot is remembered so Run stage still sets a car left on it down before the board instead of taking it for parked by the player (runner.lua `atcRoadPlaced`, one test added to the `near` rule). Test: test_run.
- D38: walkCache.store drops a moved node's copy in its old tile; walkCache.read looks EDGE_REACH_M (1500 m) further out for edges and returns each once. Test: test_roadwalk.
- D39: the mod cannot delete an area (official BeamNG.Earth has no call for it), so it tells the player once: a toast naming each "Earth Rally: <stage>" area BeamNG.Earth holds more than once, read from its area list broadcast (core._areas, internal, read tolerantly), remembered in /settings/earthRally_areaCopies.json so the same copies are not said again. Test: test_run.
- E42: earthMenuFix wraps BeamNG.Earth's credits.setUiState, so a state it should hide for reaches it as 'menu' whichever hook runs first (no frame of its text over the menu); given back on unload (main.onExtensionUnloaded). Test: test_earth_menu_fix.
- E41: not done. Start reaches the game's UI as the 'menu' nav event, which the game turns into its own MenuToggle before any page sees it (ui-vue/src/services/uiNav/eventProcessor.js:29-31). The only lever is blocking 'menu' on our page (useUINavBlocker) and closing ours from a Lua pad binding instead; that changes Escape too and cannot be checked offline. Needs an in-game try.
- D30: not done. The over-ask is BeamNG.Earth's own: its server widens every route by two map cells (server/areas.py CELL_RING = 2, a route's half at least 200 m), the same for the estimate and the download, and the mod already asks with the 300 m half the match reads. Nothing the mod sends narrows it; the mod could only show a smaller figure than it downloads.
- E45: the auto recce's opening line ("checking what map data is missing" and the like) is cleared from the stage page when the auto recce ends, unless another button's answer replaced it (EarthRally.vue). No Vue tests; script block syntax-checked with node.
- E44: already fixed by #50 (events.folderCheck hides a pack's rally whose id no pack in the import index lists, and menu.seasonCard drops a season with no round shown), so the orphan "-2" season is not listed; its files and times stay on disk, nothing deleted. Regression test added: test_menu_rally_files.
- E47: BeamNG.Earth's banner sentence in the rally block is cut to one line: up to its first ':' or '.', at most 60 characters at a word, with an ellipsis (hudFrame.shortWarn). Its host names and source lists go. Test: test_hud.
- E46: nothing left to fix. The key hints row BeamNG's footer covered was removed with the Home menu (#39, 012d76a); the page has no bottom row now. In game: check that nothing at the foot of a scrolled page sits under the footer.
- E48: with a menu up the stock stage apps are sent showStageApps = false (their state kept), so they step aside with our HUD and come back when it closes (hudFrame.build). Test: test_hud. In game: open the menu mid-stage and close it; the stage clock and progress bar must come back.
- E49: the map's Rally menu button moved from the top centre (BeamNG.Earth's pad hint at 3.4em and its notices) to the bottom left, above the game's bar and the map's place / cursor line (index.js). Clear of both maps' layouts as read from BeamNG.Earth 1.10.1's EarthMap.vue / EarthMap3d.vue; only the 2D map's cache legend (cache view) shares that corner. In game: open the map in a full rally and check the button is clear.
- F52 (#78): the code reason found. The organisers' line mostly begins at the start board (measured on this PC's 78 stages: median 3 m from it, 82% within 20 m), and a stage often starts where it turns off another road, so that junction is the line's first point or just before it. autoRecce.junctions skipped a node at the first point (`k > 1`) and never looked behind it; dressing tapes only from the start with no ATC. Now a node within 10 m of the first point, at it or behind it and within 3 m of the line carried back, is the first junction at along 0, taken as coming in straight on (autoRecce.lua); dressing tapes junctions from 15 m before the start with no ATC (dressing.lua); such a junction is not called by the co-driver (runner.lua, the landmark loop skips junctions before the start). Tests: test_autorecce, test_dressing. Needs a fresh Auto recce of the stage (junctions are written when it is matched). In game: re-run Auto recce on SS1 Shakedown and check the first junction has tape.
- F53: not done. No cheap rule: driveways are in neither the game's road map nor BeamNG.Earth's road graph as the match keeps it (side roads under 40 m are dropped as no junction, junctions.SIDE_ROAD_MIN_M), so nothing the mod reads says a driveway is there. Keeping the short stubs would mean a new matched-file field and a fresh auto recce of every stage.
- J66: already done in 1.6.1: props.lua keeps the road map's nodes in a 64 m grid (nodeIndex / candidates) that roadAt, roadCovers and nearEdges all use; a map under 2000 nodes is walked whole on purpose. Nothing to add.

## Integration and review

- Merge of fix/sweep-recce: runner.stepPlace keeps A7 (faceStage's spot) and D36 (faceAtcFrom's ATC road point); both are read every run, so neither carries over to another stage. earthAdapter keeps B22 `areaNamed` and D39 `duplicateAreas`, both reading `core.areasState()`.
- A9 test failure after the A1 test: test-only. The A1 stage moves the fake world origin; the A9 block built its road before resetting it (766 m off). No mod state leaked.
- Wraps: `resetGameplay` given back on level end, mod off, BeamMP and unload; logged once if missing. `sky.sync` / `weather.onWeather` kept on BeamNG.Earth's tables (never two deep), taken off by clearScene and by clearStrayWorld. `credits.setUiState` now noted on BeamNG.Earth's table too, so a module reload gives the old one back first.
- The game's reset with a card up (the radial menu) does nothing, as D-pad right.
- Review fixes: a timed-out add never follows an area booked for another stage of the same name; D39 leaves out names booked for several stages; Go to start at an ATC with no road map yet lands on the matched ATC road point or turns toward the start; skip transit's ATC landing passes the event id (A12); the rally approach's "at the board" uses `stageAtc` (A10); only the worker's "this run was sent already" 409 counts a resend as sent; prep Stop question reworded ("Stages not ready yet are left out of the rally.").
- Not acted on, for the owner:
  - Road-section +60 s / +10 s are a flat charge, not the game's clock advance (which only costs time if it makes you late). The owner set the numbers; whether to charge them as clock time is the owner's call.
  - Stop during prep cuts the unready stages (builder's choice, owner said "Yes" ambiguously): needs the owner's OK.
  - F52 start-junction tape: the junction's way in is taken as straight on; at a T the wrong arm may be taped. Check in game before trusting.
  - A10 drops an ATC that projects past the start; at a hairpin start a real ATC could be dropped. Only "Wasp" hits it in the owner's data.
  - A6 `pastAtc` also covers a car that rolled past the board while the stage loaded (no 60 s missed control).
  - Casual rally: the game's rewind and radial flip upright stay free on a road section.
  - F52's start junction is called at GO when the line starts past the board (no flag in the matched file).
  - New BeamNG.Earth internals (sky.sync, weather.onWeather, areasState, credits.setUiState) are guarded but not in `earthAdapter.internals()`.
  - E49's button move had no mock-up.

## In-game checks for the owner

Resets and penalties
- **R**, a PlayStation pad's reset and a wheel's reset on a single stage: back on the stage road, mended, +5 s once.
- **D-pad right** on an Xbox pad on a stage: one recovery, not two.
- Radial menu reset on a stage and in a rally: our recovery; with the results card up: nothing.
- Casual rally road section: recovery +60 s and repaired; flip +10 s. Realistic road section still asks **Recover?**.
- Skip transit to a service: the car faces in.

Placing the car
- Go to start (dev panel) on a stage with an ATC: lands 40 m before the board, facing it.
- Overmountain "Wasp" (ATC past the start): the stage runs from its start, no ATC.
- A car parked on the ATC road past the board, then Run stage: no 60 s missed control.
- Check-in arms only on entering the ATC zone.

Full rally, sky
- The sun on a February rally (sunset time).
- Manual time mid-rally stays Manual; **Ctrl + L** mid-rally in Manual keeps the player's hour.
- Weather right after the rally ends is the real weather.
- An ATC approached from the far side.
- Stop's question during prep with a controller.

Co-driver
- A drive across a real world shift mid-stage (a stage wider than ~26 km): calls stay on the road.
- Co-driver settings voice list with a controller: Enter opens it once; it pushes the rows below down.

Auto recce, menus, dressing
- Re-run Auto recce on Rally Norway SS1 Shakedown: tape at the first junction, on the right arm.
- A look-ahead download shows on the waiting stage's row.
- The duplicate-areas toast, if any copies exist: names real copies only.
- Start on a controller (E41, not done): what it opens.
- Nothing at the foot of a scrolled page sits under BeamNG's footer.
- Open the menu mid-stage and close it: the stage clock and progress bar come back.
- Open the map in a full rally: the **Rally menu** button is clear of BeamNG.Earth's hint and legend.
