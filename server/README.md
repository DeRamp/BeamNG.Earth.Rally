# Earth Rally stats server

A Cloudflare Worker with a D1 database, on the free plan. It takes the anonymous stats the Python companion sends
(over HTTPS) and answers the dashboard. Code: `src/worker.js`, the dashboard page `src/dashboard.js`. Tables: `schema.sql`. Privacy: `../PRIVACY.md`.

## Set it up (owner, once, about 15 minutes)

Run these from this `server` folder. Node is already installed on the desktop.

1. **Make a free Cloudflare account** at dash.cloudflare.com/sign-up, if you don't have one.
2. **Log in from the terminal:** `npx wrangler login`. The browser opens; allow it.
3. **Make the database:** `npx wrangler d1 create earth-rally-stats`. Copy the `database_id` it prints into
   `wrangler.toml`, replacing `PASTE-THE-ID-FROM-wrangler-d1-create-HERE`.
4. **Make the tables:** `npx wrangler d1 execute earth-rally-stats --remote --file=schema.sql`
5. **Set the dashboard key:** `npx wrangler secret put DASHBOARD_KEY`, then paste a long random password. Keep it in
   your password manager. It is never in the mod.
6. **Publish:** `npx wrangler deploy`. It prints the address, like
   `https://earth-rally-stats.<your-subdomain>.workers.dev`.
7. **Check plain HTTP works:** run `curl -i http://earth-rally-stats.<your-subdomain>.workers.dev/` (http, not
   https). It should answer `200` and "Earth Rally anonymous stats". If it answers a redirect (`301`), tell Claude.
   Don't check in a browser: browsers always switch `.dev` addresses to https.
8. **Give Claude the address.** It goes into `M.ENDPOINT` in `mod/.../earthRally/stats.lua`, as `http://...`, and
   the build is made again.

Until step 8 (done 2026-11-16: http://earth-rally-stats.station68.workers.dev), the mod still asks the question and keeps stats on the player's PC, but sends nothing.

## Update the live database (2026-11-18: error message, car, class)

The live D1 was made before these columns. Run once from this folder, then deploy:
`npx wrangler d1 execute earth-rally-stats --remote --file=migrate-2026-11-18.sql`. A second run fails with
"duplicate column name", which is harmless. New databases get them from `schema.sql`.

## Update the live database (2026-11-18b: players)

Run once from this folder, after the one above, then deploy:
`npx wrangler d1 execute earth-rally-stats --remote --file=migrate-2026-11-18b.sql`, then `npx wrangler deploy`.
It adds the install number (`install_seen` events only), which the dashboard counts as players. Since
`migrate-2026-11-19.sql` that column is unused: install_seen goes to its own table, `installs`.

## Update the live database (2026-11-19: players in a table of their own)

Run from this folder, after 2026-11-18b, then deploy, then run it once more (it is safe to repeat; the second run
sweeps up any install_seen the old Worker stored in between):
`npx wrangler d1 execute earth-rally-stats --remote --file=migrate-2026-11-19.sql`, `npx wrangler deploy`, and the
first command again. It makes `installs`, moves any install_seen rows out of `events` into it, and deletes them
from `events`. Deploying first would fail every post with install_seen in it until the table exists (the mod keeps
those and sends them later).

## Update: stage times and the Leaderboards tab (1.8.2)

The **Stages** table gains best times and sorting; a **Leaderboards** tab moderates the online board (`../online/worker`):
flagged and reported runs, every stage's runs on both boards, Approve, Hide, Restore, Move, Ban, Unban. Your
browser only ever sends the dashboard key; this Worker adds the board's admin token itself, over a service binding to
`earth-rally-board` (`wrangler.toml`), or the board's public address if the binding is missing.

Deploy in this order:

1. **The board Worker first** (it has the new admin calls, version 0.2.0): from `online/worker`, `npx wrangler deploy`.
   Check `https://earth-rally-board.station68.workers.dev/v1/health` says `"version":"0.2.0"`.
2. **Give this Worker the board's admin token:** from this `server` folder, `npx wrangler secret put BOARD_ADMIN_TOKEN`,
   then paste the board's `ADMIN_TOKEN` (the one you saved when the board was set up). It is never in git or the page.
3. **This Worker:** from this `server` folder, `npx wrangler deploy`. It needs step 1 done: the binding names
   `earth-rally-board`, which must already exist.
4. Open the dashboard, **Leaderboards**. "The board refused BOARD_ADMIN_TOKEN" means step 2's value is wrong: run it
   again. "BOARD_ADMIN_TOKEN is not set" means step 2 was skipped.

No database change for either Worker.

## Update: Earth Traffic on the same server (2026-12-04)

Earth Traffic (DeRamp/beamng-earth-traffic) sends its stats and in-game bug reports here too. Its rows go to tables
of their own (`traffic_*`), so Earth Rally's numbers are untouched. The dashboard's header switches between
**Earth Rally** (`/dashboard`) and **Earth Traffic** (`/traffic`), with the same key. Code: `src/traffic.js`,
`src/traffic_dashboard.js`. Test: `node test_traffic.mjs`.

Run these once, from this folder, in this order. Steps 1 and 2 must come before the deploy: without the bucket,
`wrangler deploy` fails (Earth Rally's updates too), and without the tables the traffic page answers an error.

1. **Tables:** `npx wrangler d1 execute earth-rally-stats --remote --file=migrate-2026-12-04-traffic.sql`
2. **Bundle store** (private logs, GPS and screenshots from reports, kept 90 days):
   `npx wrangler r2 bucket create earth-traffic-reports`. R2 is free up to 10 GB, but Cloudflare asks you to turn
   R2 on in the dashboard once (it may ask for a card; nothing is charged under the free amounts).
3. **GitHub token:** on github.com, Settings > Developer settings > Fine-grained tokens > Generate. Repository
   access: only `DeRamp/beamng-earth-traffic`. Permissions: Issues, read and write. Nothing else. Expiration: a year (the longest
   allowed); put a reminder in your calendar to make a new one, because when it runs out reports quietly go to the
   inbox instead of GitHub. Then `npx wrangler secret put GITHUB_TOKEN` and paste it. Issues it opens show as yours,
   labelled `in-game` so the fixer knows a player wrote the text.
4. **Triage key:** `npx wrangler secret put REPORT_ADMIN_KEY`, a long random password. Put the same value in the
   traffic repo's Actions secrets as `REPORT_ADMIN_KEY` (the fixer downloads report bundles with it).
5. **Publish:** `npx wrangler deploy`.
6. **Optional burst limit:** the per-address daily cap below needs nothing. For a per-minute limit as well,
   uncomment the `[[ratelimits]]` block at the end of `wrangler.toml` and deploy again (wrangler 4.36 or newer).

**Reports switch:** `REPORT_MODE` is `github` unless set. To stop new issues at once (spam), set it to `inbox`
(reports are kept, no issues) or `off` (refused) under the Worker's Settings > Variables, no deploy needed. Held
reports: `GET /v1/admin/inbox` with the triage key.

Limits in `src/traffic.js`: 3 reports a day per player and 5 per network address (kept only as a salted hash of
the address and the day), 300 reports a day in all, 40 GitHub writes a day (over that, the inbox), the same error
within 30 days added as a comment to its open issue. Reports only over HTTPS. A report the Worker did not finish
shows in the inbox after 10 minutes. To link an inbox report to an issue you made by hand:
`POST /v1/admin/report/<id>` with `{"issue": N}` and the triage key.

**Your own tests** (2026-12-04): a helper with the tester file (see the traffic repo's `helper/README.md`) marks
what it sends as a test. The `/traffic` page shows players by default and your test PCs under **My tests**. Once,
before deploying this: `npx wrangler d1 execute earth-rally-stats --remote --file=migrate-2026-12-04b-traffic-tests.sql`
(it also marks everything sent so far as tests: no player had stats then). `mark-tests.sql` does that marking again,
only while no player has the mod.

## Your dashboard

Open `https://earth-rally-stats.<your-subdomain>.workers.dev/dashboard` and type the DASHBOARD_KEY from step 5. The
browser remembers it; **forget key** at the top right clears it. Bookmark the page. It is empty until players send
stats.

**See it before setting anything up:** `node preview.mjs`, then open http://localhost:8787/dashboard. It runs the
same page on made-up data, nothing deployed, with a made-up online board on the Leaderboards tab (the board's own
Worker runs inside it). Ctrl+C stops it.

## Optional: a rate limit

Anyone can post to the address. Each session is capped at 1,000 rows, but a script could make new sessions. If the
database ever fills with junk: Cloudflare dashboard › your Worker › Settings › add a rate limiting rule for
`/v1/events`, such as 20 requests a minute per IP.

## Test it offline

`node test_worker.mjs` runs the Worker against Node's built-in SQLite. Nothing to install.

## Cost

Free plan: 100,000 requests a day, 5 GB of D1. The mod sends one batch per menu visit, so this covers thousands of
players.

## Still to check once it is live

- That the companion's posts arrive (BeamNG blocks the game's Lua from the network, so events go through the
  companion). Test in game: answer Yes, run a stage,
  open the menu, then look for rows with
  `npx wrangler d1 execute earth-rally-stats --remote --command "SELECT * FROM events LIMIT 5"`.
