-- 2026-12-04: Earth Traffic rows from the maintainer's own PCs are marked test = 1 and left out of the dashboard
-- (the helper's tester switch sends "test": true). Run ONCE, from server/, before deploying this version:
--   npx wrangler d1 execute earth-rally-stats --remote --file=migrate-2026-12-04b-traffic-tests.sql
-- (Run twice and the ALTERs fail with "duplicate column": harmless, nothing changes.)
ALTER TABLE traffic_events ADD COLUMN test INTEGER NOT NULL DEFAULT 0;
ALTER TABLE traffic_installs ADD COLUMN test INTEGER NOT NULL DEFAULT 0;
ALTER TABLE traffic_reports ADD COLUMN test INTEGER NOT NULL DEFAULT 0;
-- Everything so far came from the maintainer's tests: no player build sent stats before this.
UPDATE traffic_events SET test = 1;
UPDATE traffic_installs SET test = 1;
UPDATE traffic_reports SET test = 1;
