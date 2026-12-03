# Earth Rally

Drive real rally stages on the real roads of [BeamNG.Earth](https://github.com/TecnaGamer/BeamNG.Earth), timed,
with BeamNG.drive's own co-driver calling pacenotes worked out from the road.

**Alpha · BeamNG.drive 0.40.6 · [BeamNG.Earth](https://github.com/TecnaGamer/BeamNG.Earth/releases) 1.10+**
[Download](https://github.com/DeRamp/BeamNG.Earth.Rally/releases) · [Wiki](https://github.com/DeRamp/BeamNG.Earth.Rally/wiki) ·
[Changelog](CHANGELOG.md) · [Player guide](docs/guide.md) · [Report a bug](https://github.com/DeRamp/BeamNG.Earth.Rally/issues)

![On a stage: the stage clock, progress and the co-driver's pacenote cards](docs/media/hero-on-stage.jpg)

## What it does

* Real rallies, rebuilt from their published stage maps on BeamNG.Earth's real-world roads.
* A co-driver calls corners, hairpins, crests, jumps and cautions in the game's own voices.
* The ARA 2026 season comes with the mod. Add other rallies by dropping in their `.kml`, `.kmz` or `.gpx` map.
* Your times against the real crews' results, and against other players on online leaderboards.
* Works with keyboard or controller.

## Two ways to play

**Drive stage** is one stage on its own. You start at the time control, wait for the countdown, and race to the
flying finish. Restart as often as you like and chase your best time.

**Drive rally** is the whole event in order, on the rally's own clock. You drive the transits between stages,
check in at each time control, and service between loops. Damage carries over until the next service. Your total
goes on the rally's results against the real field.

A full rally is played in one of two modes:

* **Realistic**: no restarts. Crash out and you recover to the next service under Super Rally, with a time
  penalty for each stage you missed.
* **Casual**: recover and restart stages freely, paying only the usual few seconds a reset costs.

## Install

1. Install [BeamNG.Earth](https://github.com/TecnaGamer/BeamNG.Earth/releases) 1.10 or newer with its installer.
2. In BeamNG.Earth, open **Add-ons** > **Add from GitHub**, paste `DeRamp/BeamNG.Earth.Rally` and press **Install**.
3. For online leaderboards, paste `DeRamp/earth-rally-leaderboards` the same way, press **Install**, then
   **Start**. Tick **Start with BeamNG.Earth**.
4. Start the game with BeamNG.Earth's launcher. Keep BeamNG.Earth's roads and traffic on: the co-driver needs them.

No **Add from GitHub**? Put the zip from Releases in `mods`.

## Your first stage

1. From the main menu: **Play > Rally**, then the **Earth Rally** tile.
2. Pick **Drive stage** for a single stage, or **Drive rally** for a whole event.
3. Choose an ARA 2026 rally and a stage, then press **Drive stage**. The co-driver's notes start as you drive.

Already in BeamNG.Earth? Pause, open the **Earth Rally** tab and press **Rally menu**.

## Updating

* Updates come through BeamNG.Earth's **Add-ons** page.
* Your rallies, lines and times are kept between updates.

## Reporting bugs

[Open an issue](https://github.com/DeRamp/BeamNG.Earth.Rally/issues) with your Earth Rally, BeamNG.drive and
BeamNG.Earth versions, what happened, and the lines mentioning `earthRally` from
`%LOCALAPPDATA%\BeamNG\BeamNG.drive\current\beamng.log`. Menu will not open? See
[the player guide](docs/guide.md#the-menu-will-not-open).

## Docs

* [Wiki](https://github.com/DeRamp/BeamNG.Earth.Rally/wiki): screenshots and short how-tos
* [Player guide](docs/guide.md): stages, full rallies, controls, making your own map
* [Leaderboards](docs/online-board.md) and [privacy](PRIVACY.md): what the leaderboard and stats send
* [Making stages and rally packs](docs/making-rally-packs.md)
* [Developer docs](docs/): tests, tools and design notes

## License

MIT, see [LICENSE](LICENSE). BeamNG.Earth and BeamNG.drive belong to their authors.

Route books, photos and results belong to the organisers and name real crews: ask the event before sharing a pack.
