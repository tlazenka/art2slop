-- Apply after 001_cloud.sql as the schema owner. The original analytics
-- events stay immutable. Each accepted event updates at most one episode.
BEGIN;
SET LOCAL search_path = pg_catalog, tv_private, pg_temp;

CREATE TABLE tv_private.episode_history (
    user_id uuid,
    local_id uuid,
    series text,
    season integer,
    episode integer,
    label text NOT NULL,
    watched_seconds integer NOT NULL CHECK (watched_seconds BETWEEN 0 AND 1200),
    finished boolean NOT NULL,
    PRIMARY KEY (user_id, local_id, series, season, episode),
    FOREIGN KEY (user_id, local_id) REFERENCES profiles
);

-- Accept the episode metadata emitted by the tracking dictionary. Standalone
-- files and malformed or partial analytics must never stop the upload batch.
CREATE FUNCTION tv_private.record_episode(e events) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
    p jsonb := e.properties;
    title text := btrim(p->>'series_name');
    seconds integer := 0;
BEGIN
    IF jsonb_typeof(p->'series_name') IS DISTINCT FROM 'string'
       OR length(title) NOT BETWEEN 1 AND 512 OR title ~ '[[:cntrl:]]'
       OR jsonb_typeof(p->'season') IS DISTINCT FROM 'number'
       OR jsonb_typeof(p->'episode') IS DISTINCT FROM 'number'
       OR p->>'season' !~ '^[0-9]{1,9}$' OR p->>'episode' !~ '^[0-9]{1,9}$'
    THEN RETURN; END IF;

    CASE e.event_name
        WHEN 'play_episode' THEN
            -- Legacy starts predate origin. An automatic start alone says
            -- little, but its measured viewing and completion still count.
            IF coalesce(p->>'origin', 'manual') NOT IN ('manual', 'replay') THEN RETURN; END IF;
        WHEN 'episode_finished' THEN NULL;
        WHEN 'playback_time' THEN
            IF jsonb_typeof(p->'seconds') IS DISTINCT FROM 'number'
               OR p->>'seconds' !~ '^[1-9][0-9]{0,8}$'
            THEN RETURN; END IF;
            seconds := least(1200, (p->>'seconds')::integer);
        ELSE RETURN;
    END CASE;

    INSERT INTO tv_private.episode_history AS h
    VALUES (e.user_id, e.local_id, lower(title), (p->>'season')::integer, (p->>'episode')::integer,
            title, seconds, e.event_name = 'episode_finished')
    ON CONFLICT (user_id, local_id, series, season, episode) DO UPDATE
    SET label = least(h.label, excluded.label),
        watched_seconds = least(1200, h.watched_seconds + excluded.watched_seconds),
        finished = h.finished OR excluded.finished;
END $$;

CREATE FUNCTION tv_private.on_episode_event() RETURNS trigger
LANGUAGE plpgsql AS $$
BEGIN
    PERFORM tv_private.record_episode(NEW);
    RETURN NULL;
END $$;

-- AFTER INSERT only sees new rows, so event retries and restored copies
-- rejected by the event fingerprint never add a second viewing interval.
CREATE TRIGGER project_episode AFTER INSERT ON tv_private.events
FOR EACH ROW WHEN (NEW.event_name IN ('play_episode', 'playback_time', 'episode_finished'))
EXECUTE FUNCTION tv_private.on_episode_event();

-- Creating the trigger holds off concurrent writes until the backfill commits.
DO $$
BEGIN
    PERFORM tv_private.record_episode(e) FROM events e
    WHERE event_name IN ('play_episode', 'playback_time', 'episode_finished');
END $$;

-- Keep the API and follow-only Jaccard scores from 001. Viewing can add
-- one point per series, the same maximum weight as an explicit follow.
CREATE OR REPLACE FUNCTION tv_private.recommendations(owner installations) RETURNS jsonb
LANGUAGE sql STABLE AS $$
    WITH active AS (
        SELECT DISTINCT user_id, local_id FROM installations
        WHERE user_id <> owner.user_id OR local_id = owner.local_id
    ), signals AS (
        SELECT user_id, local_id, lower(name) AS series, min(name) AS label, 1.0 AS weight
        FROM active JOIN profiles USING (user_id, local_id)
        CROSS JOIN LATERAL unnest(follows) name
        GROUP BY user_id, local_id, lower(name)
        UNION ALL
        SELECT user_id, local_id, series, min(label),
               0.20 * least(count(*), 4) / 4
             + 0.35 * least(sum(watched_seconds), 3600) / 3600
             + 0.45 * avg(finished::int)
        FROM active JOIN episode_history USING (user_id, local_id)
        GROUP BY user_id, local_id, series
    ), by_profile AS (
        SELECT user_id, local_id, series, min(label) AS label, sum(weight) AS weight
        FROM signals GROUP BY user_id, local_id, series
    ), preferences AS (
        -- One vote per account even with multiple installations or a fork.
        SELECT user_id, series, min(label) AS label, max(weight) AS weight
        FROM by_profile GROUP BY user_id, series
    ), mine AS (
        SELECT series, weight FROM preferences WHERE user_id = owner.user_id
    ), overlap AS (
        SELECT p.user_id, sum(p.weight) AS total,
               sum(least(m.weight, p.weight)) FILTER (WHERE m.series IS NOT NULL) AS shared
        FROM preferences p LEFT JOIN mine m USING (series)
        WHERE p.user_id <> owner.user_id GROUP BY p.user_id
    ), neighbors AS (
        -- Weighted Jaccard, discounted when the only overlap is a weak signal.
        SELECT user_id, shared / (total + (SELECT sum(weight) FROM mine) - shared)
                        * least(shared, 1) AS similarity
        FROM overlap WHERE shared > 0
    ), ranked AS (
        SELECT min(p.label) AS "seriesName", sum(n.similarity * p.weight)::float8 AS score
        FROM neighbors n JOIN preferences p USING (user_id)
        WHERE NOT EXISTS (SELECT FROM mine m WHERE m.series = p.series)
        GROUP BY p.series ORDER BY score DESC, "seriesName" LIMIT 10
    )
    SELECT jsonb_build_object('recommendations', coalesce(jsonb_agg(r ORDER BY score DESC, "seriesName"), '[]'))
    FROM ranked r
$$;
COMMIT;
