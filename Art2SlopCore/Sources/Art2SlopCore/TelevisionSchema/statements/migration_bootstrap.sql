-- Run before any migration. Records which numbered sql/*.sql files ran.
CREATE TABLE IF NOT EXISTS schema_migration (
    version    INTEGER PRIMARY KEY NOT NULL CHECK (version > 0),
    name       TEXT NOT NULL UNIQUE CHECK (length(name) > 0),
    applied_us INTEGER NOT NULL CHECK (applied_us >= 0)
);
