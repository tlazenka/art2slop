-- Headline totals for the period. Time watched and listened is the measured
-- playing time of playback_time events (seconds), split by media_kind; any
-- kind but audio counts as watched. A play is a play_episode or play_media
-- event, which the app records each time an item starts.
WITH event AS (
    -- The shared base of every Wrapped query: Wrapped's events in
    -- [:start, :end), each placed in the local time it happened. Television
    -- Blaster records the device's UTC offset with every event; older events
    -- use :fallback_offset. Naming the events lets SQLite use the log's
    -- (event, occurred_at) index and skips other apps' events.
    SELECT id, event AS name, properties, occurred_at,
           occurred_at + COALESCE(json_extract(properties, '$.utc_offset'), :fallback_offset) AS local_at
    FROM analytics
    WHERE event IN ('play_episode', 'play_media', 'episode_finished', 'media_finished', 'playback_time', 'search')
      AND occurred_at >= :start AND occurred_at < :end
),
play AS (
    SELECT name, properties, occurred_at FROM event WHERE name IN ('play_episode', 'play_media')
),
watch AS (
    SELECT json_extract(properties, '$.media_kind') AS media_kind,
           json_extract(properties, '$.seconds') AS seconds
    FROM event
    WHERE name = 'playback_time'
      AND json_type(properties, '$.seconds') IN ('integer', 'real')
      AND json_extract(properties, '$.seconds') > 0
)
SELECT
    (SELECT COUNT(*) FROM play) AS plays,
    (SELECT COUNT(*) FROM play WHERE name = 'play_episode') AS episode_plays,
    (SELECT COUNT(*) FROM play WHERE name = 'play_media') AS file_plays,
    (SELECT COUNT(*) FROM event WHERE name IN ('episode_finished', 'media_finished')) AS finishes,
    (SELECT COALESCE(SUM(seconds), 0) FROM watch WHERE media_kind IS NOT 'audio') AS watched_seconds,
    (SELECT COALESCE(SUM(seconds), 0) FROM watch WHERE media_kind IS 'audio') AS listened_seconds,
    (SELECT COUNT(DISTINCT json_extract(properties, '$.series_name')) FROM play
     WHERE name = 'play_episode' AND json_type(properties, '$.series_name') = 'text') AS series,
    (SELECT COUNT(*) FROM event WHERE name = 'search') AS searches,
    (SELECT MIN(occurred_at) FROM play) AS first_played_at,
    (SELECT MAX(occurred_at) FROM play) AS last_played_at;
