-- Days with a play or play time, in local dates, and runs of consecutive
-- days. The current streak is the run that reaches :today or the day
-- before (today may not have a play yet); otherwise it is 0.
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
day AS (
    SELECT DISTINCT date(local_at, 'unixepoch') AS day
    FROM event
    WHERE name IN ('play_episode', 'play_media', 'playback_time')
),
island AS (
    SELECT day, julianday(day) - ROW_NUMBER() OVER (ORDER BY day) AS island FROM day
),
streak AS (
    SELECT COUNT(*) AS days, MIN(day) AS first_day, MAX(day) AS last_day FROM island GROUP BY island
)
SELECT (SELECT COUNT(*) FROM day) AS active_days,
       COALESCE((SELECT MAX(days) FROM streak), 0) AS longest_streak_days,
       (SELECT first_day FROM streak ORDER BY days DESC, last_day DESC LIMIT 1) AS longest_streak_start,
       (SELECT last_day FROM streak ORDER BY days DESC, last_day DESC LIMIT 1) AS longest_streak_end,
       COALESCE((SELECT days FROM streak WHERE last_day >= date(:today, '-1 day')
                 ORDER BY last_day DESC LIMIT 1), 0) AS current_streak_days;
