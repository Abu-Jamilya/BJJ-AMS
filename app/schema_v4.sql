-- v4: measurement history, editable techniques/assessments, prunable submission tokens.
CREATE TABLE measurements (
  id INTEGER PRIMARY KEY,
  athlete_id INTEGER NOT NULL REFERENCES athletes(id),
  measured_on TEXT NOT NULL,
  weight_kg REAL CHECK(weight_kg > 0 AND weight_kg <= 1000),
  height_cm REAL CHECK(height_cm > 0 AND height_cm <= 300),
  CHECK(weight_kg IS NOT NULL OR height_cm IS NOT NULL)
);
CREATE INDEX measurement_history ON measurements(athlete_id, measured_on, id);
INSERT INTO measurements(athlete_id, measured_on, weight_kg, height_cm)
  SELECT id, date('now','localtime'), weight_kg, height_cm FROM athletes
  WHERE weight_kg IS NOT NULL OR height_cm IS NOT NULL;

ALTER TABLE techniques ADD COLUMN version INTEGER NOT NULL DEFAULT 1;
ALTER TABLE assessments ADD COLUMN version INTEGER NOT NULL DEFAULT 1;

ALTER TABLE submissions ADD COLUMN created_on TEXT NOT NULL DEFAULT '';
UPDATE submissions SET created_on = date('now','localtime');

PRAGMA user_version = 4;
