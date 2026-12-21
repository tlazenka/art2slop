-- GA4-shaped analytics. Tables follow the BigQuery export's event grain:
-- one ga_event row per event, its repeated event_params as ga_event_param rows
-- (exactly one of string_value/int_value/float_value/double_value), and the
-- repeated user_properties snapshot as ga_event_user_property rows. The
-- device.*, app_info.* and similar records are flattened to columns.
--
-- Events never leave the device. Rows are written only by the recorder's
-- named statements (statements/analytics_*.sql); the tamper-evident,
-- append-only log is a later step and is not enforced here.

-- Generated from catalog/analytics-events.json. Removed events stay as
-- deprecated rows so that history keeps its references.
CREATE TABLE ga_event_catalog (
    event_name TEXT PRIMARY KEY NOT NULL CHECK (
        length(event_name) BETWEEN 1 AND 40
        AND event_name GLOB '[A-Za-z]*'
        AND event_name NOT GLOB '*[^A-Za-z0-9_]*'
    ),
    origin     TEXT NOT NULL CHECK (origin IN ('automatic', 'recommended', 'enhanced_measurement', 'custom')),
    is_action  INTEGER NOT NULL CHECK (is_action IN (0, 1)),
    deprecated INTEGER NOT NULL DEFAULT 0 CHECK (deprecated IN (0, 1))
);

CREATE TABLE ga_event_catalog_param (
    event_name TEXT NOT NULL REFERENCES ga_event_catalog (event_name),
    key        TEXT NOT NULL CHECK (
        length(key) BETWEEN 1 AND 40
        AND key GLOB '[A-Za-z]*'
        AND key NOT GLOB '*[^A-Za-z0-9_]*'
    ),
    value_type TEXT NOT NULL CHECK (value_type IN ('string', 'int', 'double')),
    required   INTEGER NOT NULL CHECK (required IN (0, 1)),
    PRIMARY KEY (event_name, key)
);

CREATE TABLE ga_event (
    event_id                        TEXT PRIMARY KEY NOT NULL CHECK (length(event_id) = 36),
    event_bundle_sequence_id        INTEGER NOT NULL UNIQUE CHECK (
        typeof(event_bundle_sequence_id) = 'integer' AND event_bundle_sequence_id > 0
    ),
    event_date                      TEXT NOT NULL CHECK (length(event_date) = 8 AND event_date NOT GLOB '*[^0-9]*'),
    event_timestamp                 INTEGER NOT NULL CHECK (typeof(event_timestamp) = 'integer' AND event_timestamp >= 0),
    event_previous_timestamp        INTEGER,
    event_name                      TEXT NOT NULL REFERENCES ga_event_catalog (event_name),
    user_id                         TEXT CHECK (user_id IS NULL OR length(user_id) BETWEEN 1 AND 256),
    user_pseudo_id                  TEXT NOT NULL CHECK (length(user_pseudo_id) = 36),
    user_first_touch_timestamp      INTEGER CHECK (user_first_touch_timestamp IS NULL OR user_first_touch_timestamp >= 0),
    stream_id                       TEXT NOT NULL CHECK (length(stream_id) BETWEEN 1 AND 64),
    platform                        TEXT NOT NULL CHECK (platform IN ('IOS', 'ANDROID', 'WEB')),
    app_info_id                     TEXT NOT NULL CHECK (length(app_info_id) BETWEEN 1 AND 255),
    app_info_version                TEXT NOT NULL CHECK (length(app_info_version) BETWEEN 1 AND 64),
    device_category                 TEXT NOT NULL CHECK (device_category IN ('mobile', 'tablet', 'desktop')),
    device_operating_system         TEXT NOT NULL CHECK (length(device_operating_system) BETWEEN 1 AND 64),
    device_operating_system_version TEXT NOT NULL CHECK (length(device_operating_system_version) BETWEEN 1 AND 64),
    device_language                 TEXT CHECK (device_language IS NULL OR length(device_language) BETWEEN 2 AND 35),
    device_time_zone_offset_seconds INTEGER NOT NULL CHECK (
        typeof(device_time_zone_offset_seconds) = 'integer'
        AND device_time_zone_offset_seconds BETWEEN -50400 AND 50400
    ),
    CHECK (event_previous_timestamp IS NULL OR event_previous_timestamp <= event_timestamp)
);

CREATE INDEX ga_event_name_time ON ga_event (event_name, event_timestamp);
CREATE INDEX ga_event_time ON ga_event (event_timestamp, event_bundle_sequence_id);

-- Events are written in non-decreasing time order; the recorder clamps a
-- clock that moved backwards (see queries/analytics_prepare.sql).
CREATE TRIGGER ga_event_time_order
BEFORE INSERT ON ga_event
WHEN NEW.event_timestamp < (SELECT MAX(event_timestamp) FROM ga_event)
  OR NEW.event_bundle_sequence_id <= (SELECT MAX(event_bundle_sequence_id) FROM ga_event)
BEGIN
    SELECT RAISE(ABORT, 'ga_event must be appended in time and sequence order');
END;

CREATE TABLE ga_event_param (
    event_id     TEXT NOT NULL REFERENCES ga_event (event_id) ON DELETE CASCADE,
    key          TEXT NOT NULL,
    string_value TEXT CHECK (string_value IS NULL OR length(string_value) <= 100),
    int_value    INTEGER CHECK (int_value IS NULL OR typeof(int_value) = 'integer'),
    float_value  REAL,
    double_value REAL CHECK (double_value IS NULL OR typeof(double_value) = 'real'),
    PRIMARY KEY (event_id, key),
    CHECK ((string_value IS NOT NULL) + (int_value IS NOT NULL)
         + (float_value IS NOT NULL) + (double_value IS NOT NULL) = 1)
);

CREATE INDEX ga_event_param_string ON ga_event_param (key, string_value);
CREATE INDEX ga_event_param_int ON ga_event_param (key, int_value);

-- Every parameter must be declared for its event with the matching value
-- column. Required parameters are checked by queries/analytics_audit.sql and
-- by the typed Swift constructors, because SQLite has no deferred row checks.
CREATE TRIGGER ga_event_param_declared
BEFORE INSERT ON ga_event_param
WHEN NOT EXISTS (
    SELECT 1
    FROM ga_event AS event
    JOIN ga_event_catalog_param AS declared ON declared.event_name = event.event_name
    WHERE event.event_id = NEW.event_id
      AND declared.key = NEW.key
      AND declared.value_type = CASE
          WHEN NEW.string_value IS NOT NULL THEN 'string'
          WHEN NEW.int_value IS NOT NULL THEN 'int'
          ELSE 'double'
      END
)
BEGIN
    SELECT RAISE(ABORT, 'event parameter is not declared for this event in the analytics catalog');
END;

-- Current user properties, snapshotted onto each event like GA4's repeated
-- user_properties record.
CREATE TABLE ga_user_property (
    key                  TEXT PRIMARY KEY NOT NULL CHECK (
        length(key) BETWEEN 1 AND 24
        AND key GLOB '[A-Za-z]*'
        AND key NOT GLOB '*[^A-Za-z0-9_]*'
    ),
    string_value         TEXT CHECK (string_value IS NULL OR length(string_value) <= 36),
    int_value            INTEGER CHECK (int_value IS NULL OR typeof(int_value) = 'integer'),
    double_value         REAL CHECK (double_value IS NULL OR typeof(double_value) = 'real'),
    set_timestamp_micros INTEGER NOT NULL CHECK (set_timestamp_micros >= 0),
    CHECK ((string_value IS NOT NULL) + (int_value IS NOT NULL) + (double_value IS NOT NULL) = 1)
);

CREATE TABLE ga_event_user_property (
    event_id             TEXT NOT NULL REFERENCES ga_event (event_id) ON DELETE CASCADE,
    key                  TEXT NOT NULL,
    string_value         TEXT,
    int_value            INTEGER,
    double_value         REAL,
    set_timestamp_micros INTEGER NOT NULL,
    PRIMARY KEY (event_id, key),
    CHECK ((string_value IS NOT NULL) + (int_value IS NOT NULL) + (double_value IS NOT NULL) = 1)
);

-- Real-time next-action model: counts of consecutive listener actions within
-- one GA session, by the local hour of the later action. Maintained by the
-- trigger below as each event's ga_session_id parameter is written, so
-- predictions never need a batch job.
CREATE TABLE ga_action_transition (
    from_event     TEXT NOT NULL REFERENCES ga_event_catalog (event_name),
    to_event       TEXT NOT NULL REFERENCES ga_event_catalog (event_name),
    local_hour     INTEGER NOT NULL CHECK (local_hour BETWEEN 0 AND 23),
    occurrences    INTEGER NOT NULL CHECK (occurrences > 0),
    last_timestamp INTEGER NOT NULL CHECK (last_timestamp >= 0),
    PRIMARY KEY (from_event, to_event, local_hour)
);

CREATE TRIGGER ga_action_transition_count
AFTER INSERT ON ga_event_param
WHEN NEW.key = 'ga_session_id'
 AND EXISTS (
     SELECT 1
     FROM ga_event AS event
     JOIN ga_event_catalog AS catalog ON catalog.event_name = event.event_name
     WHERE event.event_id = NEW.event_id AND catalog.is_action = 1
 )
BEGIN
    INSERT INTO ga_action_transition (from_event, to_event, local_hour, occurrences, last_timestamp)
    SELECT previous.event_name,
           current.event_name,
           ((current.event_timestamp / 1000000 + current.device_time_zone_offset_seconds) % 86400 + 86400) % 86400 / 3600,
           1,
           current.event_timestamp
    FROM ga_event AS current
    JOIN ga_event AS previous
      ON previous.event_bundle_sequence_id = (
          SELECT MAX(candidate.event_bundle_sequence_id)
          FROM ga_event AS candidate
          JOIN ga_event_catalog AS candidate_catalog
            ON candidate_catalog.event_name = candidate.event_name AND candidate_catalog.is_action = 1
          JOIN ga_event_param AS candidate_session
            ON candidate_session.event_id = candidate.event_id
           AND candidate_session.key = 'ga_session_id'
           AND candidate_session.int_value = NEW.int_value
          WHERE candidate.event_bundle_sequence_id < current.event_bundle_sequence_id
      )
    WHERE current.event_id = NEW.event_id
    ON CONFLICT (from_event, to_event, local_hour) DO UPDATE SET
        occurrences = occurrences + 1,
        last_timestamp = excluded.last_timestamp;
END;
