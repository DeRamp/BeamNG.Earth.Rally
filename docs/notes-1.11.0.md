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

**Fix (planned, not built).** In `stepToStart`: use `startM - along` only while the car is on the line near the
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
