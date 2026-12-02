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
