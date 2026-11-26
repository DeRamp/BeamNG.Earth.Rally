# Bug sweep: auto recce, menus, dressing, online, perf (fix/sweep-recce)

One line per item from `docs/plan-bug-sweep.md`.

- H60: a submit with no answer in 20 s is now kept (`timedOut`) and sent again every 30 s while connected; the board refuses a token used twice (worker 409 "this run was sent already"), which a resend takes as sent. Test: test_online.
- D35: a waiting stage whose look-ahead download runs shows "N km · Downloading the map · x of y" in its row's small line (main.uiRallyCard adds `ahead`, EarthRallyFull.vue prepDetail). Test: test_run.
- D36: faceAtcFrom now sets the car on a matched ATC road point 15 m or more from the board too (it was left on the raw, off-road point); the spot is remembered so Run stage still sets a car left on it down before the board instead of taking it for parked by the player (runner.lua `atcRoadPlaced`, one test added to the `near` rule). Test: test_run.
- D38: walkCache.store drops a moved node's copy in its old tile; walkCache.read looks EDGE_REACH_M (1500 m) further out for edges and returns each once. Test: test_roadwalk.
- D39: the mod cannot delete an area (official BeamNG.Earth has no call for it), so it tells the player once: a toast naming each "Earth Rally: <stage>" area BeamNG.Earth holds more than once, read from its area list broadcast (core._areas, internal, read tolerantly), remembered in /settings/earthRally_areaCopies.json so the same copies are not said again. Test: test_run.
