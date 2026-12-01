PRAGMA application_id = 1314211661;
PRAGMA user_version = 1;
CREATE TABLE athletes (
  id INTEGER PRIMARY KEY, name TEXT NOT NULL, team_group TEXT NOT NULL DEFAULT '',
  notes TEXT NOT NULL DEFAULT '', active INTEGER NOT NULL DEFAULT 1 CHECK(active IN (0,1)),
  version INTEGER NOT NULL DEFAULT 1
);
CREATE TABLE ranks (
  id INTEGER PRIMARY KEY, athlete_id INTEGER NOT NULL REFERENCES athletes(id),
  belt TEXT NOT NULL CHECK(belt IN ('white','blue','purple','brown','black')),
  stripes INTEGER NOT NULL CHECK(stripes BETWEEN 0 AND 4), awarded_on TEXT NOT NULL,
  baseline INTEGER NOT NULL DEFAULT 0 CHECK(baseline IN (0,1)), note TEXT NOT NULL DEFAULT ''
);
CREATE UNIQUE INDEX one_baseline ON ranks(athlete_id) WHERE baseline=1;
CREATE INDEX rank_history ON ranks(athlete_id,id);
CREATE TABLE techniques (
  id INTEGER PRIMARY KEY, name TEXT NOT NULL UNIQUE COLLATE NOCASE, category TEXT NOT NULL
);
CREATE TABLE sessions (
  id INTEGER PRIMARY KEY, held_on TEXT NOT NULL, kind TEXT NOT NULL,
  title TEXT NOT NULL, minutes INTEGER NOT NULL CHECK(minutes BETWEEN 1 AND 1440),
  notes TEXT NOT NULL DEFAULT '', version INTEGER NOT NULL DEFAULT 1
);
CREATE INDEX sessions_by_date ON sessions(held_on);
CREATE TABLE attendance (
  session_id INTEGER NOT NULL REFERENCES sessions(id), athlete_id INTEGER NOT NULL REFERENCES athletes(id),
  PRIMARY KEY(session_id,athlete_id)
);
CREATE INDEX attendance_by_athlete ON attendance(athlete_id,session_id);
CREATE TABLE session_techniques (
  session_id INTEGER NOT NULL REFERENCES sessions(id), technique_id INTEGER NOT NULL REFERENCES techniques(id),
  PRIMARY KEY(session_id,technique_id)
);
CREATE TABLE assessments (
  id INTEGER PRIMARY KEY, athlete_id INTEGER NOT NULL REFERENCES athletes(id),
  technique_id INTEGER NOT NULL REFERENCES techniques(id), observed_on TEXT NOT NULL,
  level INTEGER NOT NULL CHECK(level BETWEEN 1 AND 4), note TEXT NOT NULL DEFAULT ''
);
CREATE INDEX skill_history ON assessments(athlete_id,technique_id,observed_on,id);
CREATE TABLE competitions (
  id INTEGER PRIMARY KEY, name TEXT NOT NULL, event_on TEXT NOT NULL,
  place TEXT NOT NULL DEFAULT '', version INTEGER NOT NULL DEFAULT 1
);
CREATE TABLE entries (
  competition_id INTEGER NOT NULL REFERENCES competitions(id), athlete_id INTEGER NOT NULL REFERENCES athletes(id),
  result TEXT NOT NULL, PRIMARY KEY(competition_id,athlete_id)
);
CREATE TABLE rules (
  id INTEGER PRIMARY KEY CHECK(id=1), stripe_sessions INTEGER NOT NULL, stripe_skills INTEGER NOT NULL,
  belt_sessions INTEGER NOT NULL, belt_skills INTEGER NOT NULL, version INTEGER NOT NULL DEFAULT 1
);
INSERT INTO rules(id,stripe_sessions,stripe_skills,belt_sessions,belt_skills) VALUES (1,12,3,30,6);
CREATE TABLE submissions (token TEXT PRIMARY KEY, location TEXT NOT NULL);
INSERT INTO techniques(name,category) VALUES
  ('Удержание сбоку','Контроль'),('Контроль спины','Контроль'),
  ('Переход в маунт','Переходы'),('Проход открытого гарда','Гард'),
  ('Удержание гарда','Гард'),('Выход из удержания','Защита');
