-- Profiles: first name and surname kept separately (name stays the full name used everywhere),
-- the NU student ID, and when the athlete started training.
ALTER TABLE athletes ADD COLUMN first_name TEXT NOT NULL DEFAULT '';
ALTER TABLE athletes ADD COLUMN last_name TEXT NOT NULL DEFAULT '';
ALTER TABLE athletes ADD COLUMN nu_id TEXT NOT NULL DEFAULT '';
ALTER TABLE athletes ADD COLUMN training_since TEXT;
UPDATE athletes SET first_name = name;
CREATE UNIQUE INDEX athletes_nu_id ON athletes(nu_id) WHERE nu_id <> '';
PRAGMA user_version = 11;
