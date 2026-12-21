-- Binges: runs of consecutive plays from one series, each starting within
-- three hours of the play before it. Any other play, a file included, ends
-- the run. Runs of two or more episodes, longest first.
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
    SELECT id, occurred_at,
           CASE WHEN name = 'play_episode' AND json_type(properties, '$.series_name') = 'text'
                THEN json_extract(properties, '$.series_name') END AS series_name
    FROM event
    WHERE name IN ('play_episode', 'play_media')
),
ordered AS (
    SELECT id, occurred_at, series_name,
           LAG(series_name) OVER (ORDER BY occurred_at, id) AS previous_series,
           LAG(occurred_at) OVER (ORDER BY occurred_at, id) AS previous_at
    FROM play
),
numbered AS (
    SELECT series_name, occurred_at,
           SUM(CASE WHEN series_name IS NOT NULL AND previous_series IS series_name
                         AND occurred_at - previous_at <= 10800 THEN 0 ELSE 1 END)
               OVER (ORDER BY occurred_at, id ROWS UNBOUNDED PRECEDING) AS run
    FROM ordered
)
SELECT series_name, COUNT(*) AS episodes, MIN(occurred_at) AS started_at, MAX(occurred_at) AS last_started_at
FROM numbered
WHERE series_name IS NOT NULL
GROUP BY run
HAVING COUNT(*) >= 2
ORDER BY episodes DESC, started_at DESC
LIMIT :limit;
