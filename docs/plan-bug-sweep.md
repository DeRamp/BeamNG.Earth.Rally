# Bug sweep (2026-11-26)

An audit of main at 339b231 (v1.10.4-alpha). It drew on the open GitHub issues, every notes, plan and roadmap doc, a code review and a test run. The issues found to be fixed (51 of them, #23-#76) were closed on 2026-11-26. Still open: #45, #65, #70, #78.

## Owner's answers

- Scope: bugs only. That means sections A-J, L and M below. Features (N) are out. The released-but-unchecked items (K) become a test checklist, not fixes.
- Build from main. Keep feature/graphics separate.
- Penalties match the game's rally mode:
  - Stage recovery: 5 s.
  - Stage flip: free.
  - Transit recovery: 60 s.
  - Transit flip: 10 s.
- Casual Recover on a transit still repairs the car (keep as is).
- Stop during rally prep: "Yes", which is still ambiguous (cut the stages, or retry later?). It asks "are you sure?" first.
- Fold loops: keep the shorter stage lines. Those 5 stages start fresh boards.
- Upstream: write no reports for BeamNG.Earth. Handle it all inside the mod.
- Every 6 degree bend called: feels great. Leave it.

## A. Stage running, resets, penalties
1. The game's reset (keyboard R, PlayStation pads, wheels) is blocked on a stage. Redirect it instead: wrap spawn.safeReset / resetGameplay during a live stage, not reset_physics.
2. Penalties: 5 s per stage recovery, flip free (RESET_PENALTY_S 15 -> 5).
3. Transit recovery: 60 s, flip 10 s.
4. Skip transit to a service lands the car facing the old way (the #79 fix does not cover services).
5. The blank start tree board after a new start minute was never built (roadmap item 7, notes-1.2.4.md:210).
6. A car between the ATC and the start, more than 30 m from the line, is left where it is. Driving on then costs the 60 s missed-control penalty (notes-1.5.2.md:40).
7. faceStage's fallback can leave the car up to 60 m off the line (notes-1.5.2.md:42).
8. A shared approach road moves a parked car (notes-1.5.2.md:45).
9. The dev panel's Go to start still lands at the start (notes-1.5.2.md:47).
10. An ATC placed after the start in the data puts the car 40 m into the stage, facing backwards (notes-1.5.2.md:48).
11. An ATC up to 1.5 km off the line can fall outside the corridor. That triggers the 120 s "taking long to load" (notes-1.5.2.md:50).
12. faceAtc and stepPlace can pick different roads at a junction (notes-1.5.2.md:52).
13. Check-in should arm on entering the zone (notes-1.2.4.md:201).
14. On Weaver Bend, the line past the flying finish leaves the road (notes-1.6.1.md:113).
15. The Go to start wait (`facing`) is not cleared when the level ends or the mod unloads (main.lua:2687-2698, cleanup 2804-2825). `playtest` is not cleared either.
16. When the teleport to the start fails, run.moveHandle and the online run token stay in place (runner.lua:613).

## B. Full rally, transits
17. #45 and #70: the route can bring the car into a time control from the wrong side where the road map has not loaded. The fix is logged in notes-rally-loop.md finding 5.
18. A time change mid-rally is put back to Real. A Lua reload mid-rally in Manual can give back the rally's hour (notes-rally-loop.md:111-114).
19. The weather hooks set the hour but not the date, so the sun can be up to about 40 min off (plan-rally-loop.md:352).
20. setPreset(nil) keeps the rally's weather for up to 10 min after the rally (plan-rally-loop.md:389).
21. Resuming the rally that is already running does not reset `prep`, so two prep jobs can run at once (rallyRun.lua:1361-1376).
22. An area add that times out is treated as refused, so the same area could be added twice (from 1.7.3).
23. Stop during prep: add the "are you sure?" question. The cut-or-retry behaviour waits on the owner's answer.

## C. Pacenotes, co-driver
24. #65: the co-driver's positions are not rebuilt after a mid-stage world shift.
25. Very broad hilltops are not called.
26. A stepped descent can call "down" several times close together.
27. 13 hidden turns 100 m or more past a crest are still called apart (notes-recce-calls.md:72).
28. Call timing can only be set globally, not per note.
29. Co-driver settings: Enter on the voice button may fire twice with a controller. The open voice list covers the rows below it.

## D. Auto recce
30. The download estimate is 2 map cells wider than the match reads.
31. Where there is no road, the organisers' line is used and no notes are called. Steamboat has 1600 m of this.
32. A download BeamNG.Earth has already started carries on after Stop.
33. A full rally's prep is slow and reads one stage at a time on official Earth.
34. Wait for the world to settle: researched, not built (notes-1.7.3.md:65-96).
35. The look-ahead download is not shown on the waiting stage's row.
36. A matched ATC road point 15 m or more from the board is not used.
37. tools/auto_recce.py has no sparse-line bridge.
38. walkCache: a node that moves tile keeps a stale copy, and some edges are missed (low).
39. Old duplicate areas have to be deleted by hand.
40. The auto recce needs BeamNG.Earth's traffic and roads on.

## E. Menus, UI
41. Start on a controller opens the game's menu, and B closes ours.
42. BeamNG.Earth's text can flash for one frame as a menu opens.
43. The menu can lose its styling after BeamNG.Earth's map page. Build our own stylesheet.
44. A season is listed twice after its pack gains an id (orphan -2 files).
45. A stale "checking what map data is missing" message shows after an auto recce.
46. BeamNG's footer draws over our key hints.
47. BeamNG.Earth's server notice fills the rally block.
48. Stock rally apps draw over our HUD on a menu.
49. The map's Rally menu button clashes with BeamNG.Earth's hint and notice at the top centre.
50. Pictures may not show in the menu.
51. The HUD keys strip is a placeholder (#27).

## F. Stage dressing
52. #78: the first junction on Rally Norway's SS1 Shakedown has no fence.
53. Props land on roads the game's map lacks, such as driveways.
54. Stages recced before 1.6.0 get direction boards only.
55. There is no Settings switch for dressing.

## G. Rally files
56. Rules are shown but not applied. The false start is a fixed 10 s.
57. The power stage is ignored in the standings.
58. Line altitude is accepted but not used.
59. Stages more than N km across are refused (importer.lua:649).

## H. Leaderboards, online
60. A submit with no answer within 20 s is lost: it is not queued and not retried (online.lua:258-263, 489-501).
61. Slow-motion runs are not held back.

## I. BeamNG.Earth dependency (handle in the mod)
62. earthMenuFix.lua is a stopgap.
63. The stock countdown overflow workaround (220 -> 300 slots).
64. Weather and clock use hooks outside BeamNG.Earth's API, so an update could break them. Guard them.

## J. Performance
65. The co-driver at GO, the layout check every second, and feedStartClock/drawStartLine every frame for 8-10 s after GO (notes-1.6.1.md:73-77).
66. Full-map scans in nearEdges/roadAt/roadCovers need a grid index.

## L. Tooling, tests
67. selftest.py exits 1 on every run.
68. test_arearoute_e2e and test_roadgraph_e2e can hang for an hour.
69. textPack.lua `goto continue` blocks 4 test files under Lua 5.1.
70. test_selftest has one unexplained failure (hookError).
71. test_templates.py compares compressed zip bytes, which is fragile.
72. online/worker/.wrangler/ is not in .gitignore.
73. The 1.2.1 release notes list a stale known issue.

## M. Stale docs
74. README.md:50 says auto recce is greyed out on stock Earth.
75. The reset penalties are stale in guide.md and the wiki (Controls-and-settings, Driving-a-stage).
76. guide.md:84 says Casual has free recoveries.
77. The 1.10.4 controls are missing from the guide and wiki.
78. The old Recce recommended wording is in guide.md:31 and wiki/Auto-recce.md:29-30.
79. CLAUDE.md says 0.40.5.
80. roadmap.md: unticked 1.7.0 rows, #77, no 1.10.x rows, the 1.9.0 heading.
81. version-plans.md is stale.

## K. Test checklist (needs the owner's drive)
- The 1.10.1 pacenote rebuild: gradeCheck, the ray heights with RAY_BUDGET, the Casual ladder, the opening distance.
- The rally loop's drive-2 checks (notes-rally-loop.md:92-96).
- Zip packs, hand-made files, the ARA pack in the mod zip, and the two-copies warning.
- The helper's local-file add-on, the Source labels, and name typing.
- Controller on the results card. Stock apps with isActive=false.

## Builder notes
- Stop during prep: Cut (the current behaviour), plus an "are you sure?" question. The owner can change this.
- Not fixed, because each is a data or API limit or a feature: D31, D32, D33, D34, D37, D40; C25, C28; E43, E50, E51; A5; F54, F55; G56-G59; H61. Each part lists its reasons.
