# Notes: live recce (1.11.0-alpha, built on 1.10.4)

Built on 1.10.4-alpha, branch `feature/live-recce`. Owner (2026-11-30): the auto recce runs as you drive, so no
stage waits for a recce; old recce data made by an older auto recce is recced again automatically, now and for
every later change.

## What the owner decided

- Match about 1 km ahead of the car (asked for 2 km; BeamNG.Earth's road graph only reaches ~1.1 km round the car).
- Notes are added during the stage itself: a stage can start with no transit.
- Timing before a line exists: the map's start and finish on the line being driven.
- A stale line is recced again as you drive, with the new notes called; the old file goes once the new one is whole.
- A recce the player drove is never redone.
- One version number, and a test that fails when the matching code changes without it going up.
- No auto recce before a rally starts; no Auto recce button at all.

## How it works

- `liveRecce.lua`. A stage with no line (or a stale one) starts on the organisers' line, flagged as having no road:
  no notes on it. BeamNG.Earth's navgraph round the car (built again every 400 m driven) is read as it arrives,
  stitched by node name, kept in the walk cache, and its roads' ground sampled with rays. The walk cache along the
  stage is read at the start, so ground read before is matched before the car moves. On a BeamNG.Earth with
  `api.roadGraph` (the fork), the whole stage is also matched at once by the auto recce's own job, car left in place.
- `reach`: how far the organisers' line is read without a break, `EDGE_M` (150 m) inside a read. A read covers its
  farthest node and `GRAPH_M - 600 m` round the car (only when the car is among its roads). Each time reach grows by `REMATCH_M` (150 m), the stage cut at
  reach is matched with `autoRecce.match`, then the organisers' line on from there, flagged.
- `runner.takeLive`. The run takes the new line: projected, start and finish found on it again, the car's place
  followed on to it, the notes built again and the rally engine loaded again (`rallyAdapter.load`, as at the build),
  then `resync`, notes on once the stage is under way. Not in the 35 s before GO or the 5 s after it. A swap that
  fails keeps the old line and notes. The dressing is planned again every 1 km of reach; the finish boards are set
  again when the finish moves. The recce reads on for 60 s after the finish, to save the whole line.
- Once reach is the whole stage (its last `END_SLACK_M`, 250 m, need only be inside a read) it is matched whole, saved (`events.saveMatched`, stamped `recceVersion`), and the
  time is kept against that line. A run left part way saves nothing.
- `autoRecce.VERSION` (1). `events.stageLine` skips a matched line whose `recceVersion` is not it (every line made
  before this build). `tests/test_recce_version.lua` fingerprints `autoRecce.lua`, `junctions.lua` and
  `liveRecce.lua` (comments and spacing left out) against `tests/recce_version.txt`.
- The prep (`rallyRun.PREP_RECCE = false`) gets no stages; a stage that cannot be recced live (no navgraph) is held
  out of a rally, as a stage with no line was after a failed prep. The prep and Auto recce code in `main.lua` is left
  in place, unreachable from the menu, so this build can be judged before it is torn out.

## Check in game

1. A stage never recced: **Drive stage** at once. At the start line the first ~1 km has notes (a stage driven
   before: more, from the walk cache).
2. Drive it: the co-driver keeps calling past the first kilometre. Log: `live recce: notes to N m` every ~400 m.
   Listen for a call cut off or repeated at the moment of a swap: that is the rally engine being loaded again.
3. Any stutter at a swap (log gives its ms).
4. The finish is taken where it should be; the time shows on the stage page as on the current line.
5. Drive it again: it loads the saved line at once (`run checks: line = matched`).
6. A stage with a line from before this build: driven as in 1, its old line replaced at the end.
7. A full rally with stages never recced: starts at once, no "getting the stages ready".
8. Course tape and marshals appear on the part matched so far, and further on as the recce reads on.
9. A stage with a recce line from before this build: its old times still show as placed, then on the new line.
10. With BeamNG.Earth's traffic or roads off: after 45 s, "No pacenotes: turn on BeamNG.Earth's roads and traffic."
11. Match and notes times per swap in the log (`match N ms, notes N ms`), on a long stage near its end.

## Known gaps

- A run whose line is not whole at its start is not sent to the online board (the board finds a stage by its line's
  ends). A stage's first run after this build is therefore off the board.
- A road graph that never arrives for one stretch (a rebase, a reset at the wrong moment) stops reach there: no more
  notes after it on that run, and nothing saved. The next run tries again.
- Each swap matches the stage from its start again; cheap on the stages measured (14 ms for 7 km), unmeasured at 20 km.
- A time set before the whole line was known keeps the line it was set on, and may not count as placed later.
- A stage with no road graph round the car (BeamNG.Earth traffic or roads off) drives with no notes at all.
- Swapping notes reloads the whole stage in the rally engine; nothing in the mod says the game supports that
  mid-run. It is the one thing only the game can show.

## Findings while testing

### 2026-12-01: game crashed loading a stage from the main menu

- **Seen:** Run stage from the main menu, the game closed during the load (BeamNG.drive 0.40.6, this build).
- **Log:** a C++ crash on a secondary thread in `mimalloc.dll` (the game's memory allocator), 0.3 s after
  BeamNG.Earth's "Read 0 forest items" and 1.3 s after the default car spawned at (0, 0). Crash report
  `temp\crashReports\f911bcf8-a86a-47f8-8a92-e7da789b648d\`.
- **Diagnosis:** not the live recce. Earth Rally logged nothing from leaving its menu (173.8 s) to the crash
  (178.9 s): the runner had not started, so no recce, road graph read or note load had run. The crash is inside the
  level load the mod asks for with `freeroam_freeroam.startFreeroamByName` (`main.lua`), a path this branch does not
  change. Most likely a native bug in the game or BeamNG.Earth's streaming on 0.40.6; one crash, so not yet known
  whether it repeats.
- **Plan:** no mod change. Try the same stage again; if it crashes again at the same point, try loading BeamNG.Earth
  from the game's own map menu (no Earth Rally) to see if the level load alone does it, and send the crash zip to
  BeamNG.Earth if so.
- Also seen: BeamMP's extensions (MP_Console, MPModManager) load even with `--no-beammp`. Unrelated, harmless here.
