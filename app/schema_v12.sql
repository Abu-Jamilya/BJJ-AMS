-- University breaks: trainings on these days are extra, like free ones. They never count
-- as missed on the main attendance track, and anyone who trains anyway gets an extra visit.
CREATE TABLE breaks (
  id INTEGER PRIMARY KEY,
  name TEXT NOT NULL,
  starts_on TEXT NOT NULL,
  ends_on TEXT NOT NULL,
  version INTEGER NOT NULL DEFAULT 1,
  CHECK(ends_on >= starts_on)
);
PRAGMA user_version = 12;
