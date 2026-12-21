-- art2slop offline core: identity, library, playlists and settings.
--
-- This file is a migration. Art2SlopCore applies each numbered file
-- once, in order, inside a transaction, and records it in schema_migration.
-- It is SQLite with a 3.31 feature floor (no STRICT, RETURNING, UPDATE FROM,
-- iif, math functions or ->> operators) so that the iOS 15 system library
-- runs it. Times are Unix microseconds (*_us), media offsets milliseconds
-- (*_ms), identifiers lowercase UUID text: the same representation the
-- Postgres replica will use.

-- The offline account. A later server integration treats it as a temporary
-- account and adds kinds; roles (listener, producer, author, designer) are not
-- modelled yet.
CREATE TABLE account (
    account_id TEXT PRIMARY KEY NOT NULL CHECK (length(account_id) = 36),
    kind       TEXT NOT NULL CHECK (kind IN ('offline')),
    created_us INTEGER NOT NULL CHECK (created_us >= 0)
);

-- One row per database. installation_id is GA4's user_pseudo_id.
CREATE TABLE installation (
    singleton       INTEGER PRIMARY KEY NOT NULL CHECK (singleton = 1),
    installation_id TEXT NOT NULL UNIQUE CHECK (length(installation_id) = 36),
    account_id      TEXT NOT NULL REFERENCES account (account_id),
    first_open_us   INTEGER NOT NULL CHECK (first_open_us >= 0)
);

-- A JSON Schema shipped with the app. Generated from json-schema/*.schema.json.
CREATE TABLE json_schema_registry (
    schema_id   TEXT PRIMARY KEY NOT NULL CHECK (schema_id GLOB 'urn:televisionblaster:*:[0-9]*'),
    resource    TEXT NOT NULL UNIQUE CHECK (resource GLOB 'json-schema/*.schema.json'),
    is_document INTEGER NOT NULL CHECK (is_document IN (0, 1))
);

-- A video file in the Finder-visible Documents folder. The path is the file
-- identity. A filename such as "Show - S01E02.mp4" also gives an episode
-- identity: episode_key is the app's folded "series|season|episode" key, and
-- its uniqueness makes a Finder rename update the existing row, keeping its
-- progress and history, instead of creating a second item.
--
-- Library sync is a set-based reconciliation (statements/media_*.sql), not a
-- per-file workflow: availability is the folder's state at the last scan and
-- probe_status records AVAsset's answer (pending until probed).
CREATE TABLE media_item (
    media_id            TEXT PRIMARY KEY NOT NULL CHECK (length(media_id) = 36),
    relative_path       TEXT NOT NULL UNIQUE CHECK (
        length(relative_path) BETWEEN 1 AND 1024
        AND substr(relative_path, 1, 1) <> '/'
        AND instr('/' || relative_path || '/', '/../') = 0
        AND instr('/' || relative_path || '/', '/./') = 0
    ),
    title               TEXT NOT NULL CHECK (length(trim(title)) BETWEEN 1 AND 200),
    series_name         TEXT CHECK (series_name IS NULL OR length(trim(series_name)) BETWEEN 1 AND 200),
    season_number       INTEGER CHECK (season_number IS NULL OR (typeof(season_number) = 'integer' AND season_number >= 0)),
    episode_number      INTEGER CHECK (episode_number IS NULL OR (typeof(episode_number) = 'integer' AND episode_number >= 0)),
    episode_key         TEXT UNIQUE CHECK (episode_key IS NULL OR length(episode_key) >= 5),
    probe_status        TEXT NOT NULL CHECK (probe_status IN ('pending', 'playable', 'unsupported')),
    duration_ms         INTEGER CHECK (duration_ms IS NULL OR (typeof(duration_ms) = 'integer' AND duration_ms >= 0)),
    has_video           INTEGER CHECK (has_video IS NULL OR has_video IN (0, 1)),
    has_audio           INTEGER CHECK (has_audio IS NULL OR has_audio IN (0, 1)),
    file_size_bytes     INTEGER NOT NULL CHECK (typeof(file_size_bytes) = 'integer' AND file_size_bytes >= 0),
    content_modified_us INTEGER NOT NULL CHECK (content_modified_us >= 0),
    availability        TEXT NOT NULL CHECK (availability IN ('present', 'missing')),
    added_us            INTEGER NOT NULL CHECK (added_us >= 0),
    last_seen_us        INTEGER NOT NULL,
    CHECK (last_seen_us >= added_us),
    CHECK ((series_name IS NULL) = (season_number IS NULL)
       AND (series_name IS NULL) = (episode_number IS NULL)
       AND (series_name IS NULL) = (episode_key IS NULL)),
    CHECK (probe_status <> 'pending' OR (duration_ms IS NULL AND has_video IS NULL AND has_audio IS NULL)),
    CHECK (probe_status <> 'playable' OR (duration_ms IS NOT NULL AND has_video + has_audio > 0))
);

CREATE INDEX media_item_episode_order
    ON media_item (series_name, season_number, episode_number)
    WHERE series_name IS NOT NULL;

-- Operational resume point. Behavioural history (starts, completions,
-- listening time) lives only in the GA4-shaped event tables.
CREATE TABLE media_progress (
    media_id    TEXT PRIMARY KEY NOT NULL REFERENCES media_item (media_id) ON DELETE CASCADE,
    position_ms INTEGER NOT NULL CHECK (typeof(position_ms) = 'integer' AND position_ms >= 0),
    updated_us  INTEGER NOT NULL CHECK (updated_us >= 0)
);

-- A saved playlist, or the single 'queue' playlist built from the current
-- selection. rules_json is a playlist-rules document (JSON Schema
-- urn:televisionblaster:playlist-rules:1). The store validates the whole
-- document before writing; SQL keeps the relational minimum.
CREATE TABLE playlist (
    playlist_id TEXT PRIMARY KEY NOT NULL CHECK (length(playlist_id) = 36),
    kind        TEXT NOT NULL CHECK (kind IN ('saved', 'queue')),
    name        TEXT NOT NULL CHECK (length(trim(name)) BETWEEN 1 AND 100),
    rules_json  TEXT NOT NULL CHECK (
        json_valid(rules_json)
        AND json_type(rules_json) = 'object'
        AND json_extract(rules_json, '$.version') = 1
    ),
    created_us  INTEGER NOT NULL CHECK (created_us >= 0),
    updated_us  INTEGER NOT NULL,
    CHECK (updated_us >= created_us)
);

CREATE UNIQUE INDEX playlist_single_queue ON playlist (kind) WHERE kind = 'queue';

CREATE TABLE playlist_item (
    playlist_id TEXT NOT NULL REFERENCES playlist (playlist_id) ON DELETE CASCADE,
    position    INTEGER NOT NULL CHECK (typeof(position) = 'integer' AND position >= 0),
    media_id    TEXT NOT NULL REFERENCES media_item (media_id) ON DELETE CASCADE,
    PRIMARY KEY (playlist_id, position),
    UNIQUE (playlist_id, media_id)
);

CREATE INDEX playlist_item_media ON playlist_item (media_id);

-- Singleton settings documents, each validated against its registered schema.
CREATE TABLE settings_document (
    schema_id  TEXT PRIMARY KEY NOT NULL REFERENCES json_schema_registry (schema_id),
    body_json  TEXT NOT NULL CHECK (
        json_valid(body_json)
        AND json_type(body_json) = 'object'
        AND json_extract(body_json, '$.version') = 1
    ),
    updated_us INTEGER NOT NULL CHECK (updated_us >= 0)
);

CREATE TRIGGER settings_document_requires_document_schema
BEFORE INSERT ON settings_document
WHEN (SELECT is_document FROM json_schema_registry WHERE schema_id = NEW.schema_id) IS NOT 1
BEGIN
    SELECT RAISE(ABORT, 'settings_document requires a document schema');
END;
