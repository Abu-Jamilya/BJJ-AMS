-- v10: excused absences, cancelled sessions, terms, student fund payments, inactivity alerts.

-- An athlete excused for a period (injury, exams...). Main sessions held while excused don't count
-- against their attendance percentage, unless they attended anyway.
CREATE TABLE excusals (
  id INTEGER PRIMARY KEY,
  athlete_id INTEGER NOT NULL REFERENCES athletes(id),
  starts_on TEXT NOT NULL,
  ends_on TEXT NOT NULL,
  reason TEXT NOT NULL,
  note TEXT NOT NULL DEFAULT '',
  version INTEGER NOT NULL DEFAULT 1,
  CHECK(ends_on >= starts_on)
);
CREATE INDEX excusals_by_athlete ON excusals(athlete_id, starts_on);

-- A cancelled session stays in the schedule but never counts as held.
ALTER TABLE sessions ADD COLUMN cancelled INTEGER NOT NULL DEFAULT 0 CHECK(cancelled IN (0,1));
ALTER TABLE sessions ADD COLUMN cancel_reason TEXT NOT NULL DEFAULT '';

-- University terms, used for term reports and the student fund.
CREATE TABLE terms (
  id INTEGER PRIMARY KEY,
  name TEXT NOT NULL,
  starts_on TEXT NOT NULL,
  ends_on TEXT NOT NULL,
  fund_amount REAL CHECK(fund_amount IS NULL OR fund_amount >= 0),
  version INTEGER NOT NULL DEFAULT 1,
  CHECK(ends_on >= starts_on)
);

-- One student fund payment per athlete per term.
CREATE TABLE fund_payments (
  id INTEGER PRIMARY KEY,
  athlete_id INTEGER NOT NULL REFERENCES athletes(id),
  term_id INTEGER NOT NULL REFERENCES terms(id),
  paid_on TEXT NOT NULL,
  amount REAL NOT NULL CHECK(amount >= 0),
  note TEXT NOT NULL DEFAULT '',
  version INTEGER NOT NULL DEFAULT 1,
  UNIQUE(athlete_id, term_id)
);

-- Days without training before an athlete appears in "Haven't trained recently".
ALTER TABLE rules ADD COLUMN inactive_days INTEGER NOT NULL DEFAULT 14 CHECK(inactive_days BETWEEN 1 AND 365);

PRAGMA user_version = 10;
