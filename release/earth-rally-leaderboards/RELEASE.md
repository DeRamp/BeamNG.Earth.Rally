<!-- Draft for DeRamp/earth-rally-leaderboards v0.2.1.
Tag: v0.2.1 (the companion's VERSION). Title: Earth Rally Leaderboards 0.2.1: connects on more PCs.
Full release: leave the pre-release box unticked (BeamNG.Earth's Add-ons page installs only the newest full release).
Asset: exactly one file, earth_rally_online.py, copied from the Earth Rally repository's online/companion/ at the
release commit. Body: everything below this comment. -->

Connects to the leaderboards on PCs whose own certificates fail the check.

Works with [Earth Rally](https://github.com/DeRamp/BeamNG.Earth.Rally) 1.8.0-alpha+ · [BeamNG.Earth](https://github.com/TecnaGamer/BeamNG.Earth/releases) 1.10+

### Fixed
* "certificate has expired" when picking a name or sending a run: the helper now falls back to its own copy of the
  leaderboard's root certificates ([#81](https://github.com/DeRamp/BeamNG.Earth.Rally/issues/81)).
* If the PC's date or time is wrong, the error now says so.

---
**Update:** in BeamNG.Earth, open **Add-ons**, find **Earth Rally Leaderboards** and press **Update**.

[README](https://github.com/DeRamp/earth-rally-leaderboards/blob/main/README.md) · [Privacy](https://github.com/DeRamp/BeamNG.Earth.Rally/blob/main/PRIVACY.md)
