# Bug sweep notes

- A1: the game's reset (R, pads, wheels, radial menu) is no longer blocked on a live stage or in a rally; `resetGameplay` is wrapped then and does our recovery (Back on the road + repair; the rally's recovery key). D-pad right acts once. Files: main.lua, rallyRun.lua (reset_physics out of BLOCKED), earthRally.json.
- A2: stage reset +5 s (RESET_PENALTY_S 15 -> 5), flip free. Files: runner.lua, settings.lua, hudFrame.lua, earthRally.json.
- A3: rally road section: recovery +60 s, flip +10 s, kept in R.road (`rec<n>`); Casual recovery still repairs. Realistic transit still asks Recover?. Files: rallyRun.lua, main.lua (flipUpright), EarthRallyFull.vue.
- A4: skip transit to a service sets the car down on the road facing in (from where it was). Files: rallyRun.lua (goToStop, faceIntoStop).
- A15: Go to start's `facing` and `playtest` cleared at level end (playtest kept if it asked for that level), mod off and unload. Files: main.lua.
- A16: teleport to the start fails: moveHandle and online run token released. Files: runner.lua.
