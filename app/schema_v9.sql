-- v9: sessions of a repeating training can be edited one by one. An edited session keeps its link
-- to the repeating training but is marked customized, so later changes to the training skip it.
ALTER TABLE sessions ADD COLUMN customized INTEGER NOT NULL DEFAULT 0 CHECK(customized IN (0,1));

-- Before v9, editing an upcoming session cut it loose from its repeating training. Link such
-- sessions back when they sit on one of the training's days, at its start time, within its dates,
-- and the training has no other session that day.
UPDATE sessions SET customized = 1, series_id = (
    SELECT r.id FROM series r
    WHERE sessions.held_on BETWEEN r.starts_on AND r.ends_on
      AND sessions.start_time = r.start_time
      AND (',' || r.weekdays || ',') LIKE ('%,' || (CASE strftime('%w', sessions.held_on) WHEN '0' THEN '7' ELSE strftime('%w', sessions.held_on) END) || ',%')
      AND NOT EXISTS (SELECT 1 FROM sessions o WHERE o.series_id = r.id AND o.held_on = sessions.held_on)
    ORDER BY r.id LIMIT 1)
WHERE series_id IS NULL AND held_on > date('now','localtime')
  AND EXISTS (
    SELECT 1 FROM series r
    WHERE sessions.held_on BETWEEN r.starts_on AND r.ends_on
      AND sessions.start_time = r.start_time
      AND (',' || r.weekdays || ',') LIKE ('%,' || (CASE strftime('%w', sessions.held_on) WHEN '0' THEN '7' ELSE strftime('%w', sessions.held_on) END) || ',%')
      AND NOT EXISTS (SELECT 1 FROM sessions o WHERE o.series_id = r.id AND o.held_on = sessions.held_on));

PRAGMA user_version = 9;
