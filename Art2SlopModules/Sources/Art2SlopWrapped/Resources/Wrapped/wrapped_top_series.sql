-- Series by measured playing time, then by plays.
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
episode AS (
    SELECT name,
           json_extract(properties, '$.series_name') AS series_name,
           CASE WHEN name = 'playback_time' AND json_type(properties, '$.seconds') IN ('integer', 'real')
                     AND json_extract(properties, '$.seconds') > 0
                THEN json_extract(properties, '$.seconds') ELSE 0 END AS seconds
    FROM event
    WHERE name IN ('play_episode', 'episode_finished', 'playback_time')
      AND json_type(properties, '$.series_name') = 'text'
      AND length(trim(json_extract(properties, '$.series_name'))) > 0
)
SELECT series_name,
       SUM(name = 'play_episode') AS plays,
       SUM(name = 'episode_finished') AS finishes,
       SUM(seconds) AS seconds
FROM episode
GROUP BY series_name
HAVING SUM(name = 'play_episode') > 0 OR SUM(seconds) > 0
ORDER BY seconds DESC, plays DESC, series_name
LIMIT :limit;
