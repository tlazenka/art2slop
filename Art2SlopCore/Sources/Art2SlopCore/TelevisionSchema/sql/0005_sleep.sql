-- Sleep analysis samples read from HealthKit (HKCategoryTypeIdentifier
-- .sleepAnalysis), imported incrementally with an anchored object query.
-- The app only reads Health data; it never writes samples back.

CREATE TABLE sleep_sample (
    sample_id   TEXT PRIMARY KEY NOT NULL CHECK (length(sample_id) = 36),
    start_us    INTEGER NOT NULL CHECK (typeof(start_us) = 'integer' AND start_us >= 0),
    end_us      INTEGER NOT NULL CHECK (typeof(end_us) = 'integer'),
    stage       TEXT NOT NULL CHECK (stage IN (
        'in_bed', 'asleep_unspecified', 'asleep_core', 'asleep_deep', 'asleep_rem', 'awake'
    )),
    source_name TEXT CHECK (source_name IS NULL OR length(source_name) BETWEEN 1 AND 200),
    imported_us INTEGER NOT NULL CHECK (imported_us >= 0),
    CHECK (end_us > start_us AND end_us - start_us <= 86400000000)
);

CREATE INDEX sleep_sample_time ON sleep_sample (start_us, end_us);

-- The archived HKQueryAnchor for each imported sample type.
CREATE TABLE health_sync_anchor (
    sample_type TEXT PRIMARY KEY NOT NULL CHECK (sample_type IN ('sleep_analysis')),
    anchor      BLOB NOT NULL CHECK (length(anchor) > 0),
    updated_us  INTEGER NOT NULL CHECK (updated_us >= 0)
);
