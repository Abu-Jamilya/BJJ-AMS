-- Contact details: a phone number and a Telegram username (stored without the @).
ALTER TABLE athletes ADD COLUMN phone TEXT NOT NULL DEFAULT '';
ALTER TABLE athletes ADD COLUMN telegram TEXT NOT NULL DEFAULT '';
PRAGMA user_version = 13;
