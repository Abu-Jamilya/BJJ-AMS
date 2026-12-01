ALTER TABLE athletes ADD COLUMN weight_kg REAL CHECK(weight_kg > 0 AND weight_kg <= 1000);
ALTER TABLE athletes ADD COLUMN height_cm REAL CHECK(height_cm > 0 AND height_cm <= 300);

UPDATE sessions SET kind='Conditioning' WHERE kind='ОФП';
UPDATE session_templates SET kind='Conditioning' WHERE kind='ОФП';
UPDATE entries SET result = CASE result
  WHEN 'Заявлен' THEN 'Registered'
  WHEN 'Участвовал' THEN 'Competed'
  WHEN 'Золото' THEN 'Gold'
  WHEN 'Серебро' THEN 'Silver'
  WHEN 'Бронза' THEN 'Bronze'
  WHEN 'Снялся' THEN 'Withdrew'
  ELSE result END;
UPDATE session_templates SET name='Group No-Gi' WHERE id=1 AND name='Групповая No-Gi';
UPDATE session_templates SET title='Group training' WHERE id=1 AND title='Групповая тренировка';
UPDATE session_templates SET title='Open mat' WHERE id=2 AND title='Открытый ковёр';
PRAGMA user_version = 3;
