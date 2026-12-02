# Earth Rally: a plan for each version

> Historical: this page is no longer kept up to date. [`roadmap.md`](roadmap.md) is the current plan.

The order of work inside each version from docs/roadmap.md, what each step depends on, and when the version is done.
Every version: UI changes are shown to the user as mock-ups before they are built; while the user tests, reports are
logged (docs/notes-<version>.md), not fixed on the spot; a release only when the user says.

## 1.2.2: the stage display works

1. In-game test of what is built (the on-stage display, the radial menu, long names). First, on any machine:
   `python tools/selftest.py --check-install`, then drive Maryhill Up (or `python tools/selftest.py`).
2. If the display still fails: the new log lines (`stage layout: ...`, `HUD streams (run ...)`) say whether the
   layout or the data is missing.
3. The blank start board after a new start minute (roadmap 7): runner.feedStartClock against the game's
   `rescheduleNextSSStart` (docs/ideas-1.2.0.md).
4. First real run of the self-test (tools/selftest.py): check the AI drives a BeamNG.Earth stage, fix what doesn't.
5. Fix the 1.2.1 release notes' known issue (the display bug was the install script, not the release zip).

Done: the display seen in game through a whole stage; the self-test passes on Maryhill Up.

## 1.3.0: stages for everyone

The full order and the reasoning are in docs/plan-1.3.0.md. In short, and not in the obvious order:

0. Answer the auto recce's three unknowns with a throwaway spike, building nothing. They are the only real unknowns in
   this version, and if one fails the whole shape of it changes -- better to know in an afternoon than at the end.
1. Version checks at startup (23): small, and it protects everything after.
2. Stage pre-loading with how much is loaded on screen (21); mock-up first. Before the auto recce, not after: a
   road-graph read is cached-only, and this is what puts the corridor's cells on disk for it.
3. The auto recce (1): the backbone, and the large one, in this mod's own Lua on api.roadGraph -- not a companion
   add-on. Stage page mock-up first. Revisit the self-test's settle gate when
   it lands -- that gate is a workaround for the problem this step fixes properly.
4. Folder-based import (4), the automatic ATC (3), and dropping the late-start penalty: contained, offline tests,
   and the easiest to drop if the auto recce needs the time.
5. Release 1.3.0 as a **full** release, tested on a clean PC rather than this one; ask TecnaGamer to list Earth
   Rally (mod + auto recce) in the add-on registry.

Nothing goes upstream for 1.3.0 (the user, 2026-11-13): the api.hudHide pull request was drafted, reviewed and
dropped -- docs/plan-1.3.0.md, "The strips: no pull request" -- and the mount call Earth Rally already uses stays,
with the strips now given back on every way out of a run.

Not in 1.3.0: the self-test's co-driver check, which moved to the co-driver version (1.5.0, which did not reach it) with the rest of
that work. Note that
until it is done `tools/selftest.py` exits 1 on every run, so it is a report to read rather than a gate to trust
(docs/plan-1.3.0.md says what it would take to make it one meanwhile).

Done: on a clean PC, a dropped-in map's stages drive without a recce, with no Python installed. **Released
2026-11-13.** Step 1 (version checks), step 2 (pre-loading before the start) and step 4 (folders, the automatic ATC,
the late-start penalty) were not reached and are now 1.3.2, which is what step 4 said would happen if the auto recce
needed the time. It did.

## 1.3.1: the auto recce fetches what it needs

The full plan is docs/plan-1.3.1.md.

1. Measure the box against the corridor over the 116 stages here: it decides whether the box form of area_add is a
   fallback worth having, and it builds nothing.
2. Upstream, into the pull request that is already open rather than a second one: explicit points on area_plan and
   area_add, and api.preloadRoute over them -- with a mod-to-server-and-back test, which 1.3.0 did without and paid
   for four times over.
3. The mod asks for the stretch its coverage record says is missing, behind has('preloadRoute'), and the player says
   yes to the download first.
4. The screen (**mock-up first**): downloading as a phase in front of matching; a fifth ending for a refused
   download.

Done: a map dropped in for ground never driven matches its stages, having asked first. **Released
2026-11-14.**

Two things went differently from the plan above and are worth keeping. Step 2's `api.preloadRoute` was not written:
`area_plan` / `area_add` with explicit points is the whole of what was needed, so the upstream change is two calls
and not three -- less to ask of TecnaGamer and less for him to maintain. And step 3's `has('preloadRoute')` became
`has('areaRoute')` for the same reason. Step 4's four phases became one button, at the user's direction: price, ask,
download, go, match, with every press doing the same thing.

## 1.3.2: the first stage goes right

Six contained items, in the order that makes each one smaller. No new unknowns, and nothing here needs BeamNG.Earth
to change, so unlike 1.3.0 and 1.3.1 this version can be finished without waiting on anyone.

1. **Version checks at startup (23).** ✔ **Built.** First, as it was first in 1.3.0's plan, and for the same
   reason: it protects everything after it, and a mod that says plainly "BeamNG.Earth changed under me" is worth
   more than a mod that half-works. Small, offline-testable. `versions.lua`: the game's version said and its rally
   engine gated, BeamNG.Earth's API major told apart from its minor (a 2.x was called "too old" before), and the
   seven internals it has no API for checked by name, because nothing in its version number mentions them.
2. **The no-ATC start guard (`docs/notes-1.3.0.md` #1).** ✔ **Built**, and that note records what was built and
   the one thing that turned out differently. Set the car down beyond the start zone rather than inside
   it, and do not accept "stopped on the line" until the car has moved since it was placed -- the same two moves
   `M.DRIVEN_THERE_MIN_M` already makes on the ATC path. Before the automatic ATC, not after: it is the actual
   reported bug, it is a handful of lines, and it is the honest fix for anyone who keeps a stage without controls.
   **One question for the user first** (asked in the notes, still unanswered): after you drive up and stop on a
   no-ATC stage's line, is it still a flat 12 s (`NO_ATC_START_S`, which exists so the co-driver's 10-second call
   fits), or a real start minute as checking in gives you? The guard is the same either way.
3. **The automatic ATC (3).** ~50 m before the start, walked back along the road -- so every stage starts the same
   way and the special case above is retired rather than maintained. Uses the matched line's own geometry, which
   every stage now has.
4. **No penalty for a late start.** A new minute instead, as a real rally does. Small, and it stops the world's
   loading from costing time, which is the same complaint pre-loading answers from the other side.
5. **Naming a rally from its map file (4).** ✔ **Built**, and not what this step said it was. The folders were
   never the problem -- every Placemark is read wherever it sits in a KML -- the NAME was: three of the twelve
   rallies here came in as "Main Route Book", "Main Route Book" and "(Main Route Book)", because that is what the
   organisers called the document inside all three files, and two more carried ".kmz" in the middle of their name.
   A document name that says nothing about which rally it is now gives way to the file's name, which is the one
   thing that does tell those three apart. The rule is deliberately not "prefer the file name when another rally
   has this one already", which would depend on the order the folder is read in and so could name the same three
   files differently on another machine. `importer.NAME_RULES` re-imports what is already on disk once, keeping
   every rally's id, so the three on this machine are renamed without the player doing anything.
6. **Stage pre-loading before the start (21), mock-up first.** The corridor loaded while you wait at the control,
   with a loaded % on screen and the start available whenever you want it. Last because it is the only M in the
   list and because 1.3.1's downloader is the machinery it stands on -- `areaPlan` / `areaAdd` / `areaStatus` over
   the stage corridor is already written, tested and in a release; this is a second caller of it with a different
   trigger and a screen of its own.

Done: **released 2026-11-14**, with steps 1, 2 and 5 built and "Quick start on the line" dropped from Settings
on the way (the user: "drop qikc start on line from settings"). Steps 3, 4 and 6 -- the automatic ATC, the
late-start penalty and pre-loading before the start -- were not reached, and a 1.3.3 drafted to carry them was
emptied the same day (the user): the automatic ATC and the start-minute question dropped outright, pre-loading and
the late-start penalty moved to on the stage (now 1.6.0). docs/roadmap.md has both, under Dropped and
under 1.6.0.

What came out of this version that was not in the plan: the no-ATC start's guard turned out not to be
belt-and-braces over the placement but the whole of the fix at a start inside a hairpin, which is why the trigger
is now a pure function with its own tests; roadmap item 4 was not about folders at all; and 90 of the 116 stages
here have no arrival control, so what read like an edge case was the ordinary path.

## 1.4.0: rally files

Built on the branch `rally-files` alongside on the stage, and released first (the user, 2026-11-14), so every version
after it moved up one. The spec is docs/rally-file.md, the approved mock-up docs/mockups-rally-files/menu.html.

1. The format and the pack importer: a season, rally or stage manifest; maps, itinerary, results, rules, pictures;
   a folder or a zip; ids kept across a rename.
2. Boards: a stage's leaderboard against the real field, a rally total, season standings from each rally's
   finishing order (power-stage points left out, the user).
3. The menus (mock-up first): Rallies > season > rally > stage, Standings, Results, Rules.
4. Three reviews' fixes, then the user's first look: the leaderboard shows the crews either side of you, the pause
   tab is one button, the menu opens where it was left, the SS column fits a stage run three times.

Done: **released 2026-11-14**, with the user's ARA Nationals 2026 pack imported and its menus looked at in game.
Not yet seen in game: a pack imported from a zip (only a folder was).

## 1.5.0: the co-driver

Built on the branch `pacenotes` alongside on the stage, and released first (the user, 2026-11-14), so on the stage
moved up to 1.6.0. Was 1.6.0, 1.5.0 and 1.4.0 before. docs/pacenotes-1.5.0.md has every call, its figures, and what
the user decided along the way.

1. Agreed with the user what the overhaul covers: 17 note types, the gravel and tunnel calls left out.
2. Heights along the line: jumps, dips, hills; crests from the driver's sight (the second drive: "Crests should be
   detected based on driver visibility, not elevation change"); "down" at the top of a downhill from flat road (the
   third drive).
3. Corners: hairpin / square, tightens / opens, chicane, twisty, long sweepers (the first drive), cautions; checked
   against the game's own stages' notebooks (`tools/pacenote_benchmark.py`) and the user's lines
   (`tools/pacenote_survey.py`).
4. Bridges for lines matched in the game (`tools/auto_recce.py --bridges-only`; the first drive).
5. Every call fitted to what the player's co-driver voice says (`rallyAdapter.speaks`).

Done: **released 2026-11-14**, after four drives by the user ("looks great!"), with a debugger's and a contrarian's
review over every build. Not reached: the self-test's co-driver check (step 0 of the plan:
`drivelineRoute:setVehicleTracker()` is the lead; docs/plan-1.3.0.md has the findings) and co-driver settings (26),
both for the user to place.

## 1.6.0: on the stage

Moved ahead of the rally file (the user, 2026-11-14); it was 1.6.0, then 1.4.0 until the rally files took that
number, then 1.5.0 until the co-driver was released first. Not yet planned in detail. **Next.**

1. Course tape (5) and junction direction signs (6) from the junction data the auto recce finds.
2. Ghost car and replays (27). Before the rally file now, so where a ghost's run is kept (on this machine, per
   stage, until 1.7.0's file can carry it) is to settle first.
3. Atmosphere (29): spectators, marshals, radio points.
4. Height profiles / stage sketches (15).
5. Stages wider than ~26 km (8): follow BeamNG.Earth's world shifts mid-stage (API 1.7's onBeamNGEarthRebased).
6. Stage pre-loading before the start (21), mock-up first, and no penalty for a late start: both moved here from
   1.3.2's unreached steps 6 and 4, which say what each is.

Done: a long stage with tape, signs and a ghost, end to end.

## 1.7.0: make and share stages

1. The Earth Rally file format (19): versioned, one file per rally; stages carry line, heights, controls, notes;
   imports write it; old event files converted.
2. Rally setup mode (18): recce with no line, place ATC / start / finish / stop with a key, save as a stage.
3. Top-down editor (11): stage line and controls on BeamNG.Earth's map, drag controls, reroute along roads (uses
   1.3.0's routing), edit existing stages; keeps edits when the source map is re-imported (warns).
4. Friends' times through shared files (20). Local leaderboards against real results came in 1.4.0.

Done: the user makes a stage in game, shares the file, and it runs on another PC with no recce.

## 1.8.0: the full rally

1. Run the whole rally (9): stage order, running total, timecard.
2. Itineraries (10): loops, road sections with target times and early / late penalties.
3. Service (24): service areas in the file and the editor, repairs in full-rally mode.
4. Rally-mode recovery (17): the game's resets off on stage; prompts with controls shown; a full repair's penalty
   to agree.
5. Weather and time of day per stage (25); split times (15).

Done: a full imported rally (e.g. Olympus) driven start to finish with service.

## 2.0.0: public release

1. Install and update from BeamNG.Earth's Add-ons page (22).
2. A starter pack of stages and a tutorial.
3. Championship mode (28); pick your rally and recce car (12, 13); a recovery vehicle (14).
4. Decide on online leaderboards (20).

Done: a new player installs it from the Add-ons page and finishes a stage without help.
