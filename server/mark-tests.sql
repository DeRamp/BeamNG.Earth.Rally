-- Mark every Earth Traffic row up to now as the maintainer's test (e.g. after testing with a helper whose tester
-- switch was off). Only while no player has the mod: afterwards it would hide real players too. From server/:
--   npx wrangler d1 execute earth-rally-stats --remote --file=mark-tests.sql
UPDATE traffic_events SET test = 1;
UPDATE traffic_installs SET test = 1;
UPDATE traffic_reports SET test = 1;
