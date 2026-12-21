-- Local calendar years with any play, play time or search, newest first.
-- Run over all time; each year becomes a Wrapped period.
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
)
SELECT DISTINCT CAST(strftime('%Y', local_at, 'unixepoch') AS INTEGER) AS year
FROM event
WHERE name IN ('play_episode', 'play_media', 'playback_time', 'search')
ORDER BY year DESC;
