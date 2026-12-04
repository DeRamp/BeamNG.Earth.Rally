-- Earth Rally stats (+stats): the D1 database. Apply with
--   npx wrangler d1 execute earth-rally-stats --remote --file=schema.sql
CREATE TABLE IF NOT EXISTS events (
  id INTEGER PRIMARY KEY,
  day TEXT NOT NULL,            -- YYYY-MM-DD, no time of day
  event TEXT NOT NULL,
  session TEXT NOT NULL,        -- random, new each time the game starts, never reused
  mod TEXT, game TEXT, earth TEXT,
  rally TEXT, stage TEXT, pass INTEGER, result TEXT, time_s INTEGER, resets INTEGER, line TEXT,
  stages_done INTEGER, stages_total INTEGER,
  code TEXT, module TEXT,
  message TEXT, car TEXT, cls TEXT,  -- added 2026-11-18 (migrate-2026-11-18.sql for the live table)
  install TEXT                  -- unused since 2026-11-19 (install_seen goes to installs); added by migrate-2026-11-18b.sql
);
CREATE INDEX IF NOT EXISTS events_day ON events (day, event);
CREATE INDEX IF NOT EXISTS events_session ON events (session);
CREATE INDEX IF NOT EXISTS events_err ON events (event, code, module, mod, day);   -- errors: first seen, cheaply

-- players: one row per install number and day, from install_seen. A table of its own, with no row number, so an
-- install cannot be matched to the session rows sent alongside it (added 2026-11-19, migrate-2026-11-19.sql)
CREATE TABLE IF NOT EXISTS installs (
  install TEXT NOT NULL, day TEXT NOT NULL, mod TEXT, game TEXT, earth TEXT,
  PRIMARY KEY (install, day)
) WITHOUT ROWID;

-- rows older than a year, as monthly counts (worker.js prune)
CREATE TABLE IF NOT EXISTS archive (month TEXT, event TEXT, rally TEXT, stage TEXT, result TEXT, n INTEGER);

-- Earth Traffic (DeRamp/beamng-earth-traffic), the second mod on this server (added 2026-12-04,
-- migrate-2026-12-04-traffic.sql). Its own tables, so Earth Rally's rows and queries are untouched. Posts carry
-- app: "traffic" (worker.js -> traffic.js).
CREATE TABLE IF NOT EXISTS traffic_events (
  id INTEGER PRIMARY KEY,
  day TEXT NOT NULL,            -- YYYY-MM-DD, no time of day
  event TEXT NOT NULL,          -- session_start | drive | error
  session TEXT NOT NULL,        -- random, new each game start
  mod TEXT, game TEXT, earth TEXT,
  region TEXT,                  -- drive: ISO 3166-2 (US-UT, DE-BY) or a country (FI)
  grade TEXT,                   -- drive: real | nearby | model | none (how good the traffic data was there)
  minutes INTEGER,              -- drive: minutes on highways in that region at that grade
  code TEXT, module TEXT, message TEXT,
  test INTEGER NOT NULL DEFAULT 0  -- 1: from the maintainer's own PC (helper tester switch), not a player
);
CREATE INDEX IF NOT EXISTS traffic_events_day ON traffic_events (day, event);
CREATE INDEX IF NOT EXISTS traffic_events_session ON traffic_events (session);
CREATE INDEX IF NOT EXISTS traffic_events_err ON traffic_events (event, code, module, mod, day);

-- players, as installs (one row per install number and day, nothing linking it to a session)
CREATE TABLE IF NOT EXISTS traffic_installs (
  install TEXT NOT NULL, day TEXT NOT NULL, mod TEXT, game TEXT, earth TEXT,
  test INTEGER NOT NULL DEFAULT 0,
  PRIMARY KEY (install, day)
) WITHOUT ROWID;

-- in-game bug reports (traffic.js postReport): one row per report the helper sent. The bundle (logs, GPS, screenshot)
-- is in R2 (BUNDLES, traffic/<id>.json.gz), never here. reporter: a random number kept on the player's PC for reports
-- only (the daily limit), never the stats install number.
CREATE TABLE IF NOT EXISTS traffic_reports (
  id TEXT PRIMARY KEY,          -- the game's random report id (32 hex), so a resend is not a second issue
  day TEXT NOT NULL, at INTEGER NOT NULL,
  reporter TEXT NOT NULL,
  ip TEXT,                      -- salted hash of the address and the day, for the per-address limit; never the address
  sig TEXT,                     -- the first error line's signature, for duplicates
  status TEXT NOT NULL,         -- pending | issue | comment | inbox | linked (inbox report turned into an issue by hand)
  issue INTEGER,                -- the GitHub issue it made or was added to
  bundle INTEGER NOT NULL DEFAULT 0,
  mod TEXT, region TEXT, category TEXT,
  body TEXT,                    -- inbox only: the cleaned report, kept until it is turned into an issue
  test INTEGER NOT NULL DEFAULT 0
);
CREATE INDEX IF NOT EXISTS traffic_reports_day ON traffic_reports (day, reporter);
CREATE INDEX IF NOT EXISTS traffic_reports_status ON traffic_reports (status, at);
CREATE INDEX IF NOT EXISTS traffic_reports_sig ON traffic_reports (sig, day);
