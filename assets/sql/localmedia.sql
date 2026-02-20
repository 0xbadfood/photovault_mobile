CREATE TABLE IF NOT EXISTS localmedia (
  id INTEGER PRIMARY KEY,
  path TEXT UNIQUE,
  upload_name TEXT,
  mime_type TEXT,
  file_size INTEGER,
  last_modified INTEGER,
  checksum TEXT NULL,
  transmit_status TEXT,
  is_new INTEGER
);
