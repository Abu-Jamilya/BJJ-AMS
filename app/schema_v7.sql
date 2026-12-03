-- v7: main vs free-to-attend trainings. Main trainings (evening No-Gi, open mat) count toward
-- attendance percentages; free ones (mornings, Sunday open session) are tracked as extra training.
ALTER TABLE sessions ADD COLUMN optional INTEGER NOT NULL DEFAULT 0 CHECK(optional IN (0,1));
ALTER TABLE session_templates ADD COLUMN optional INTEGER NOT NULL DEFAULT 0 CHECK(optional IN (0,1));
ALTER TABLE series ADD COLUMN optional INTEGER NOT NULL DEFAULT 0 CHECK(optional IN (0,1));

UPDATE session_templates SET optional = 1 WHERE name = 'No-Gi training · morning';
INSERT INTO session_templates(name, title, club, kind, minutes, start_time, weekdays, optional)
  SELECT 'No-Gi open session · Sunday', 'NU Grappling', 'NU Grappling', 'No-Gi', 120, '18:00', '7', 1
  WHERE NOT EXISTS (SELECT 1 FROM session_templates WHERE name = 'No-Gi open session · Sunday');

-- Planned sessions already generated from the morning template's repeating trainings become free too.
UPDATE series SET optional = 1 WHERE start_time = '09:00' AND weekdays = '1,3,5';
UPDATE sessions SET optional = 1 WHERE series_id IN (SELECT id FROM series WHERE optional = 1);

PRAGMA user_version = 7;
