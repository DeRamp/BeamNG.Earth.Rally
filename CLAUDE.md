# Earth Rally

BeamNG.drive 0.40.6 mod (Lua, `mod/earth_rally/`) that runs real rally stages on BeamNG.Earth, with Python tools in
`tools/`. `docs/roadmap.md` is the source of truth for what each version holds.

## How the owner works

- **An issue means a plan, not a change.** When the owner reports a problem or idea, give the diagnosis, the fix and
  the files it touches, then stop. Build only when told. Small fixes go in the next patch, new systems in a later minor.
- **UI: as minimal as it can be** (the owner, 2026-11-19): show the player only what they need to play. No
  sources, internals or explanations of how something works ("weather from Open-Meteo", API names, file names);
  a note only when the player must do something or would otherwise be misled. Mock-ups and builds alike.
- **UI: mock-up first** (`docs/mockups-<version>/*.html`, 1920x1080, now/proposed toggle; `docs/mockups-1.2.0/hud.html`
  is the pattern) and wait for OK. Skip the mock-up when the owner has already specified the design.
- **While the owner is testing, log, don't fix:** findings go in `docs/notes-<next version>.md` with the diagnosis.
- **Never touch the live game** (close, launch, install into, start BeamNG) without asking, every time.
- **Start the game only through BeamNG.Earth's launcher**, never Steam (Steam skips the world server):
  `..\beamng.earth\.venv\Scripts\python.exe launcher.py --no-beammp --no-update-check` from the `beamng.earth` folder,
  in a new console. On a restart, wait until no BeamNG.Earth Python process is left, plus a few seconds, then
  confirm the launcher, its server and `BeamNG.drive.exe` are all running.
- **Never install, tag or release without being told.** Pushing your own branch and merging finished work into
  `main` (below) needs no extra ask. Never force-push.
- Never move windows on the owner's desktop.
- The owner dictates by speech-to-text; stray pacenote words ("left 4", "over crest") in a message are game audio.

## Branches and releases

- **Bug fixes only until the alpha MVP is out** (the owner, 2026-11-15); features stay planned in the roadmap.
  README, wiki and posts carry no version number: they say alpha.
- Each feature or fix gets its own branch or worktree from `main`. `v1.2.0`, `v1.1.0`, `auto-test` are history only.
- **Landing work on `main`**, once it is done and `/handoff` is clean: `git fetch`, merge `origin/main` into your
  branch, fix any conflicts, rerun the touched tests, then merge your branch into `main` and push `main`. No PR
  needed. Merge, never rebase shared history. If the push is rejected, fetch and repeat.
- Release = tag `vX.Y.Z-alpha` on `main` + GitHub **full** release (not pre-release: BeamNG.Earth's Add-ons page only sees full releases) with
  `dist/earth_rally-X.Y.Z-alpha.zip` as the only asset (the ARA 2026 pack is inside it; never attach another zip), only when
  the owner asks: `/release` (`tools/release.py`).
- **Confirm the number with the owner before every release** (the owner, 2026-11-19): say the number you propose
  and why, and wait for a yes before tagging. Size decides it, not the branch name:
  - **Patch** (`1.9.1` -> `1.9.2`): fixes and small improvements to what is already there, even several at once.
  - **Minor** (`1.9.x` -> `1.10.0`): a major new feature or system.
  - When unsure, propose the patch and ask.
- **Feature builds carry no version number of their own.** One is named after the release it is built on, plus a
  short feature name: `1.6.2-alpha+stats` ("built on 1.6.2, the stats feature"). That goes in `M.VERSION`, the zip
  name and the docs header (`Built on 1.6.2`). The real number is given only when the owner says to merge and
  release it, counted from whatever `main` holds then, by the size rule above and confirmed with the owner (a big
  feature on 1.6.2 → 1.7.0; a fix or small improvement → 1.6.3). Branch: `feature/<name>`.
- Rally data (events, recces, matched lines, times, `Rally Docs/`, KML) is organisers' material: never in git.

## Checking work

- Offline tests (no game needed, LuaJIT via `lupa`): `python tests/run_tests.py test_geo` runs one test.
- **Run only the tests the change touches**, not the whole suite by habit.
- Skip `test_arearoute_e2e` and `test_roadgraph_e2e` unless the work touches BeamNG.Earth downloads or the road
  graph: they are slow, and fail after 300 s (`E2E_TIMEOUT_S`) if stuck.
- `tools/selftest.py` reports the co-driver check as skipped (it cannot hear the co-driver offline); its exit code
  reflects the other checks.
- `tools/playtest.py` installs, launches and drives a stage: it touches the live game, so ask first.
- The real check is the owner driving it.
- **Auto recce changes bump `autoRecce.VERSION`.** Matched lines carry the version that made them; an older one is
  recced again as it is driven. `test_recce_version` fails when `autoRecce.lua`, `junctions.lua`, `liveRecce.lua` or
  `geo.lua` change: bump the version, then `RECORD=1 python tests/run_tests.py test_recce_version` (add `SAME_VERSION=1` only
  for a change that cannot alter a line, and say why in the commit).

## Before handing a build over

Run `/handoff`: the touched tests, then the `debugger` and `contrarian` agents (`.claude/agents/`) in parallel, then
fix what is real and say which objections you are not acting on and why. Never skip it.

## Writing README, changelog and release notes

Every change to `README.md` or `CHANGELOG.md`, and every GitHub release body, follows
[`docs/writing-standard.md`](docs/writing-standard.md). Read it before writing any of them. Check word counts with
`wc -w` before committing.
