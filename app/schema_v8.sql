-- v8: flexible promotion rules. For each target (next stripe, next belt) the coach defines up to
-- three paths. An athlete is ready when ANY path is complete; a path is complete when ALL of its
-- conditions are met. Bonus points (free sessions, competitions, medals) are shown as a plus and
-- can also be used as a condition.
CREATE TABLE promotion_conditions (
  id INTEGER PRIMARY KEY,
  target TEXT NOT NULL CHECK(target IN ('stripe','belt')),
  path INTEGER NOT NULL CHECK(path BETWEEN 1 AND 3),
  position INTEGER NOT NULL,
  metric TEXT NOT NULL,
  value REAL NOT NULL CHECK(value >= 0)
);
CREATE INDEX promotion_rules_by_target ON promotion_conditions(target, path, position);

-- Bonus points per free session, competition entered and medal won.
ALTER TABLE rules ADD COLUMN bonus_free REAL NOT NULL DEFAULT 1;
ALTER TABLE rules ADD COLUMN bonus_competition REAL NOT NULL DEFAULT 3;
ALTER TABLE rules ADD COLUMN bonus_gold REAL NOT NULL DEFAULT 5;
ALTER TABLE rules ADD COLUMN bonus_silver REAL NOT NULL DEFAULT 3;
ALTER TABLE rules ADD COLUMN bonus_bronze REAL NOT NULL DEFAULT 2;

-- Default rule: at least 66% of main sessions, and the club's existing minimum number of sessions.
INSERT INTO promotion_conditions(target, path, position, metric, value)
  SELECT 'stripe', 1, 1, 'main_pct', 66 UNION ALL
  SELECT 'stripe', 1, 2, 'main_sessions', stripe_sessions FROM rules UNION ALL
  SELECT 'belt', 1, 1, 'main_pct', 66 UNION ALL
  SELECT 'belt', 1, 2, 'main_sessions', belt_sessions FROM rules;

PRAGMA user_version = 8;
