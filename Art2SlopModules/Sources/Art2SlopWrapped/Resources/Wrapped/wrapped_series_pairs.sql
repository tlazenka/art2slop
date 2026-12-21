-- Series that follow each other: one series' episode, then another's, the
-- second starting within three hours of the first with no other play in
-- between. Directional, most frequent first.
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
    SELECT series_name, occurred_at,
           LAG(series_name) OVER (ORDER BY occurred_at, id) AS previous_series,
           LAG(occurred_at) OVER (ORDER BY occurred_at, id) AS previous_at
    FROM play
)
SELECT previous_series AS from_series, series_name AS to_series, COUNT(*) AS transitions
FROM ordered
WHERE previous_series IS NOT NULL AND series_name IS NOT NULL
  AND previous_series <> series_name AND occurred_at - previous_at <= 10800
GROUP BY previous_series, series_name
ORDER BY transitions DESC, from_series, to_series
LIMIT :limit;
