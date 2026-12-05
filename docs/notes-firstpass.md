# First-pass leaderboard upload (fix/first-pass-upload)

Built on 1.11.2-alpha.

## The bug

A stage with no road line yet, or a stale one after an auto recce version bump, is recced as it is driven. That run
was never sent to the online board, and the player was not told.

## The fix

- The mod asks for the run token before GO with only where the stage starts (`provisional`, length 0).
- At the finish it waits for the whole line, up to 60 s, then sends the run with that line's stage.
- The worker (0.3.0) finds or makes the stage then, if it starts within 500 m of the token's start.
- A run whose line never becomes whole is not sent, and the stage's Online tab says why.

## Deploy order

Deploy the worker first. It also carries main's undeployed reset-rule changes (5 s per reset).
A mod on the old worker gets "the leaderboard does not take a stage's first drive yet" for a first pass.
Old mods are unaffected by the new worker.

## Check in game

- Delete a stage's matched line and drive it with the leaderboard on: the time shows on the Online tab.
- Drive it again: the same board, both times on it.
- Start a first pass and quit mid-stage: nothing sent, no error spam.
