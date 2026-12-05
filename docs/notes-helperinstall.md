# Leaderboards helper, installed from the game

Built on 1.11.1 (`1.11.1-alpha+helperinstall`, branch `feature/leaderboard-install`); released as 1.11.2-alpha.

The owner (2026-12-04): players should not have to add the Leaderboards helper by hand. Modelled on Earth Traffic's
`helperinstall.lua`. He chose **one press**: BeamNG.Earth installs an add-on only after the player agrees to its
notice, so nothing installs on its own, and turning Leaderboards on installs nothing.

- The helper pop-up (#77) and the leaderboard card's can't-reach state show the notice and **Install** (or **Start**
  for an installed helper that is stopped, **Try again** after a failure). Install also turns Leaderboards on.
- `earthRally/helperInstall.lua` drives BeamNG.Earth's Add-ons page calls (`beamngEarth_settings.uiAddons`,
  `uiAddonAdd`, `uiAddonInstall(id, true)`, `uiAddonManage(id, 'autostart_on' | 'start')`), then waits for the
  helper's hello. Without those calls the manual steps show, as before.
- The controller's A lands on Not now, never on Install.

To check in game: those page calls are BeamNG.Earth's own, not its documented API, and were read from an older
copy (2026-11-14). Confirm on 1.10.1-beta that Install adds, downloads and starts the helper.
Also check that `uiAddons()` carries `connected` and `loaded` (fail fast when the app is gone, no add before the list
is in), and that `uiAddonManage(id, 'stop')` works (Restart for a helper that runs but does not answer).
