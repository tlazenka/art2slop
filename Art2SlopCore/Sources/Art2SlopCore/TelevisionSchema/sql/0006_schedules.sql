-- Bedtime alarms (AlarmKit) and the local-notification log.

-- spec_json is a bedtime-schedule document (urn:televisionblaster:bedtime-schedule:1).
-- alarm_id is AlarmKit's alarm UUID once the schedule has been handed over.
CREATE TABLE bedtime_schedule (
    schedule_id TEXT PRIMARY KEY NOT NULL CHECK (length(schedule_id) = 36),
    spec_json   TEXT NOT NULL CHECK (
        json_valid(spec_json)
        AND json_type(spec_json) = 'object'
        AND json_extract(spec_json, '$.version') = 1
    ),
    alarm_id    TEXT UNIQUE CHECK (alarm_id IS NULL OR length(alarm_id) = 36),
    playlist_id TEXT REFERENCES playlist (playlist_id) ON DELETE SET NULL,
    created_us  INTEGER NOT NULL CHECK (created_us >= 0),
    updated_us  INTEGER NOT NULL,
    CHECK (updated_us >= created_us),
    CHECK (playlist_id IS json_extract(spec_json, '$.playlistId') OR playlist_id IS NULL)
);

-- Generated from the notification-preferences schema's category enum.
CREATE TABLE notification_category (
    category TEXT PRIMARY KEY NOT NULL CHECK (category GLOB '[a-z]*' AND category NOT GLOB '*[^a-z_]*')
);

-- Every scheduled notification. candidate_key makes each fun notification
-- happen at most once (for example one streak message per night).
CREATE TABLE notification_log (
    notification_id  TEXT PRIMARY KEY NOT NULL CHECK (length(notification_id) = 36),
    category         TEXT NOT NULL REFERENCES notification_category (category),
    candidate_key    TEXT NOT NULL UNIQUE CHECK (length(candidate_key) BETWEEN 3 AND 200),
    scheduled_for_us INTEGER NOT NULL CHECK (scheduled_for_us >= 0),
    created_us       INTEGER NOT NULL CHECK (created_us >= 0),
    delivered_us     INTEGER,
    opened_us        INTEGER,
    CHECK (delivered_us IS NULL OR delivered_us >= created_us),
    CHECK (opened_us IS NULL OR (delivered_us IS NOT NULL AND opened_us >= delivered_us))
);

CREATE INDEX notification_log_time ON notification_log (scheduled_for_us);
