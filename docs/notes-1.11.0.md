# Notes for 1.11.0 (found while testing the alpha polish build)

## Transit from MTC In to the start says "back" instead of the distance (Aidan, 2026-12-02)

Every time on Cathedral (Rally Colorado), sometimes elsewhere. The stock proximity readout on the way from the time
control to the start line shows "back" instead of the metres to go.

**Diagnosis.** In `stepToStart` (runner.lua) the distance sent to the stock readout is `run.startM - along`, where
`along` is where the car projects onto the *stage line*. It does not check how far the car is from the line. On the
way from the time control the car is often off the line (the time control is beside the road, or the road in meets
the stage partway), and the nearest point of the stage can be well past the start, e.g. where the stage loops back
past the time control. `along` is then bigger than `startM`, the distance goes negative, and the stock app draws a
negative start-line distance as "back". The same snap can also fire "Back up behind the start line." early, since
that test (`along > startM + 2 and off <= START_ZONE_OFF_M`) does not check the car is near the start either.

**Fix (built 2026-12-02).** In `stepToStart`: use `startM - along` only while the car is on the line near the
start (off <= OFF_ROUTE_M and within ~100 m of the start point, as the missed-ATC check in `stepToAtc` already does);
otherwise send the straight distance to the start point, as `stepToAtc` does for the time control. Give the
"Back up" test the same near-the-start condition. Test in `tests/test_run.lua`: a line that loops back past the time
control, car off the line by the loop, `toControlM` positive. Files: `runner.lua`, `tests/test_run.lua`.

## Control hints should follow the device in use (Aidan, 2026-12-02)

"If someone is using a controller, the controls at the bottom should be for them."

**Now.** The hints are fixed text, a mix of both: the menu's bottom bar (`EarthRallyPrompts.vue`) always shows
controller A / B / Y plus the keyboard's Ctrl+Alt+K; the finish and "Load the stage?" cards
(`app.earthRallyResults.vue`) always show A / B, and the next-stage line says "Ctrl+Alt+K"; the loading screen
(`EarthRallyLoading.vue`) shows both Shift+E and Y; the HUD's start-line hint (`app.earthRallyHud.vue`) says
"Interact (Shift+E)"; the pause menu tab (`EarthRallyTab.vue`) says Ctrl+Alt+K.

**Plan.** One small component, `EarthRallyKey.vue`, that draws a hint for an action (ok, back, context, menu, skip)
as the glyph of the device last used: the game's own binding component (`BngBinding`, which already switches
between keyboard and pad glyphs) if 0.40.6 exposes it to mods, else our own: last input from `cardInput.lua`'s
`isPad` source check, sent to the UI with the HUD stream, with Enter / Esc / Shift+E / Ctrl+Alt+K on keyboard and
A / B / Y / the pad's menu binding on a controller. Then every hint above uses it. Needs checking in the game files
first: whether `BngBinding` is usable from a mod page, and what opens our menu on a pad (Ctrl+Alt+K has no pad
binding today, so a pad player is told a key they can't press). Files: the five above, a new `EarthRallyKey.vue`,
possibly `cardInput.lua` and `hudFrame.lua`.

**Built 2026-12-02** (`pad.js`, the game's `focusIfController` flag): pad hints only with a pad in use, keyboard keys
only otherwise. Menu bar: A / B / Y, or Ctrl+Alt+K. Finish and load cards: A / B, or Enter. Next-stage line: View or
Ctrl+Alt+K. Loading screen: Y or Shift+E. HUD: "Interact" or "Interact (Shift+E)". Pause tab: the Ctrl+Alt+K line
only on keyboard. Outside a rally a pad has no button for our menu: see Escape below.

## Escape while driving should open the rally menu (Aidan, 2026-12-02)

"When you press escape while doing any kind of driving in the mod, it should open the rally menu and let you back
out to the main menu instead of just opening the main menu."

**Now.** Esc (and a pad's Start) is the game's own pause menu. Our menu is reached by Ctrl+Alt+K, the pause menu's
Earth Rally tab, or a pad's View during a full rally.

**Built 2026-12-02** as planned, plus: a pause menu reached from our own page is never sent back (Escape there may
be the game's toggle: no trap), and Main menu with a run under way asks once (a rally saved; a stage run ends).

**Plan.** While a stage, transit or rally of ours is under way, the game's pause menu opening (seen in
`main.onUiChangedState`, as the menu already watches the UI state) is sent on to our menu instead, on the page the
run belongs to (the time card in a rally, the stage page otherwise). Our menu gets two quiet buttons at the top:
"Game menu" (the game's own pause menu, for its options; marked so it is not sent on again) and "Main menu" (a
rally saved first as Save and quit does, a stage stopped, then the game's return to its main menu). Esc / Start on
our menu closes it back to driving, as now. That also gives a pad a way into our menu at any time. Files:
`main.lua`, `menuPause.lua`, `EarthRally.vue`, `store.js`, `tests/test_run.lua`. To check in game first: that the
pause menu's state name is stable in 0.40.6 and that sending it on doesn't flash the game's menu.

## Left for a later patch (pre-release review, 2026-12-02)

* **A crashed rally's kept sky and weather** (`earthAdapter.setScene`, `sceneKept`): after a crash mid-rally, the
  player's weather kept for that rally stays in the settings file. A single stage with a weather pick taken later
  gives that old weather back at its end. Fix: tie `sceneKept` to the rally's id and use it only on that rally's
  resume. Not done before 1.11.1: rare (needs a crash mid-rally), and the fix touches the rally resume path.
* **The board's own rule for rewinds** (`online/worker/src/checks.js`): already-flagged runs (Cathedral) keep their
  flag; clearing them, or excusing a rewind on the server, needs the worker deployed. Waiting on Aidan.
* **Escape redirect**: not yet checked in game (pause route timing, the game staying paused after our page closes).
