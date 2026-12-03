-- v6: session leaders, the club's real weekly templates, broad training topics,
-- athlete birth date/gender, and tournament divisions with brackets.

-- Who led each training (a coach or a senior student).
ALTER TABLE sessions ADD COLUMN leader TEXT NOT NULL DEFAULT '';
ALTER TABLE session_templates ADD COLUMN leader TEXT NOT NULL DEFAULT '';
ALTER TABLE series ADD COLUMN leader TEXT NOT NULL DEFAULT '';
-- Usual days for a template (ISO weekday numbers, e.g. '2,4'), used by "Repeat weekly".
ALTER TABLE session_templates ADD COLUMN weekdays TEXT NOT NULL DEFAULT '';

-- The club's three regular trainings replace the starter templates.
DELETE FROM template_athletes;
DELETE FROM template_techniques;
DELETE FROM session_templates;
INSERT INTO session_templates(name, title, club, kind, minutes, start_time, weekdays) VALUES
  ('No-Gi training · evening', 'NU Grappling', 'NU Grappling', 'No-Gi', 120, '18:00', '2,4'),
  ('No-Gi training · morning', 'NU Grappling', 'NU Grappling', 'No-Gi', 120, '09:00', '1,3,5'),
  ('Open mat', 'NU Grappling', 'NU Grappling', 'Open Mat', 120, '18:00', '6');

-- Broad topics instead of specific techniques. Starter techniques that no session,
-- template, series or assessment uses are removed; anything in use is kept.
DELETE FROM techniques
WHERE id <= 6  -- the six starters were always seeded first
  AND name IN ('Side control','Back control','Transition to mount','Open guard pass','Guard retention','Pin escape')
  AND NOT EXISTS (SELECT 1 FROM session_techniques WHERE technique_id = techniques.id)
  AND NOT EXISTS (SELECT 1 FROM template_techniques WHERE technique_id = techniques.id)
  AND NOT EXISTS (SELECT 1 FROM series_techniques WHERE technique_id = techniques.id)
  AND NOT EXISTS (SELECT 1 FROM assessments WHERE technique_id = techniques.id);
INSERT OR IGNORE INTO techniques(name, category) VALUES
  ('Takedowns', 'Standing'), ('Wrestling', 'Standing'), ('Judo throws', 'Standing'),
  ('Guard passing', 'Top game'), ('Pins and control', 'Top game'), ('Back takes', 'Top game'),
  ('Guard', 'Bottom game'), ('Sweeps', 'Bottom game'), ('Escapes', 'Bottom game'),
  ('Arm submissions', 'Submissions'), ('Chokes', 'Submissions'), ('Leg locks', 'Submissions'),
  ('Positional sparring', 'Training'), ('Sparring', 'Training'), ('Drilling', 'Training'), ('Conditioning', 'Training');

-- Athlete details used for tournament divisions.
ALTER TABLE athletes ADD COLUMN birth_date TEXT;
ALTER TABLE athletes ADD COLUMN gender TEXT NOT NULL DEFAULT '' CHECK(gender IN ('', 'Male', 'Female'));

-- A division groups entrants of one competition by format, gender, age, belt and weight.
CREATE TABLE divisions (
  id INTEGER PRIMARY KEY,
  competition_id INTEGER NOT NULL REFERENCES competitions(id),
  name TEXT NOT NULL,
  format TEXT NOT NULL DEFAULT '',
  gender TEXT NOT NULL DEFAULT '',
  age_min INTEGER, age_max INTEGER,
  weight_min REAL, weight_max REAL,
  belts TEXT NOT NULL DEFAULT '',          -- comma-separated belt keys; empty = any belt
  version INTEGER NOT NULL DEFAULT 1
);
CREATE INDEX divisions_by_competition ON divisions(competition_id);
ALTER TABLE entries ADD COLUMN division_id INTEGER REFERENCES divisions(id);
ALTER TABLE entries ADD COLUMN weigh_in_kg REAL CHECK(weigh_in_kg > 0 AND weigh_in_kg <= 1000);

-- Single-elimination bracket. Round 1 is the first round; slot numbers start at 0.
CREATE TABLE matches (
  id INTEGER PRIMARY KEY,
  division_id INTEGER NOT NULL REFERENCES divisions(id),
  round INTEGER NOT NULL,
  slot INTEGER NOT NULL,
  athlete1_id INTEGER REFERENCES athletes(id),
  athlete2_id INTEGER REFERENCES athletes(id),
  winner_id INTEGER REFERENCES athletes(id),
  method TEXT NOT NULL DEFAULT '',
  UNIQUE(division_id, round, slot)
);

PRAGMA user_version = 6;
