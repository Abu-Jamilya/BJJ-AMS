ALTER TABLE athletes ADD COLUMN club TEXT NOT NULL DEFAULT '';
ALTER TABLE sessions ADD COLUMN club TEXT NOT NULL DEFAULT '';

CREATE TABLE session_templates (
  id INTEGER PRIMARY KEY,
  name TEXT NOT NULL,
  title TEXT NOT NULL,
  club TEXT NOT NULL DEFAULT '',
  kind TEXT NOT NULL,
  minutes INTEGER NOT NULL CHECK(minutes BETWEEN 1 AND 1440),
  notes TEXT NOT NULL DEFAULT '',
  version INTEGER NOT NULL DEFAULT 1
);
CREATE TABLE template_athletes (
  template_id INTEGER NOT NULL REFERENCES session_templates(id),
  athlete_id INTEGER NOT NULL REFERENCES athletes(id),
  PRIMARY KEY(template_id, athlete_id)
);
CREATE TABLE template_techniques (
  template_id INTEGER NOT NULL REFERENCES session_templates(id),
  technique_id INTEGER NOT NULL REFERENCES techniques(id),
  PRIMARY KEY(template_id, technique_id)
);
INSERT INTO session_templates(name, title, kind, minutes) VALUES
  ('Групповая No-Gi', 'Групповая тренировка', 'No-Gi', 90),
  ('Open Mat', 'Открытый ковёр', 'Open Mat', 60);
PRAGMA user_version = 2;
