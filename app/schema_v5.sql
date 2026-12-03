-- v5: schedule. Sessions may be planned for future dates, have an optional start time,
-- and can be generated from a repeating series (e.g. every Tue and Thu at 19:00).
CREATE TABLE series (
  id INTEGER PRIMARY KEY,
  title TEXT NOT NULL,
  club TEXT NOT NULL DEFAULT '',
  kind TEXT NOT NULL,
  minutes INTEGER NOT NULL CHECK(minutes BETWEEN 1 AND 1440),
  notes TEXT NOT NULL DEFAULT '',
  start_time TEXT NOT NULL DEFAULT '',
  weekdays TEXT NOT NULL,            -- ISO weekday numbers, e.g. '2,4' for Tue and Thu
  starts_on TEXT NOT NULL,
  ends_on TEXT NOT NULL,
  version INTEGER NOT NULL DEFAULT 1
);
CREATE TABLE series_techniques (
  series_id INTEGER NOT NULL REFERENCES series(id),
  technique_id INTEGER NOT NULL REFERENCES techniques(id),
  PRIMARY KEY(series_id, technique_id)
);

ALTER TABLE sessions ADD COLUMN start_time TEXT NOT NULL DEFAULT '';
ALTER TABLE sessions ADD COLUMN series_id INTEGER REFERENCES series(id);
CREATE INDEX sessions_by_series ON sessions(series_id, held_on);
ALTER TABLE session_templates ADD COLUMN start_time TEXT NOT NULL DEFAULT '';

PRAGMA user_version = 5;
