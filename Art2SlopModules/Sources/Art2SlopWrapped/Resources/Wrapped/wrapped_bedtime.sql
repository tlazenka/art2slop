-- Late nights: plays that started from 21:00 to 03:59 local time. A night is
-- named by the evening it began, so 00:30 on the 2nd belongs to the night of
-- the 1st. The usual bedtime is the median of each night's first late play,
-- counted in minutes after noon so that 23:30 and 00:30 are neighbours; with
-- an even count the two middle nights are averaged. The favourite hour is
-- the local hour with the most plays, at any time of day.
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
    SELECT local_at, (CAST(local_at AS INTEGER) % 86400 + 86400) % 86400 / 60 AS minute_of_day
    FROM event
    WHERE name IN ('play_episode', 'play_media')
),
late AS (
    SELECT date(local_at - 43200, 'unixepoch') AS night, (minute_of_day + 720) % 1440 AS minute_after_noon
    FROM play
    WHERE minute_of_day >= 1260 OR minute_of_day < 240
),
night AS (
    SELECT night, MIN(minute_after_noon) AS first_minute_after_noon FROM late GROUP BY night
),
ranked AS (
    SELECT first_minute_after_noon,
           ROW_NUMBER() OVER (ORDER BY first_minute_after_noon) AS ordinal,
           COUNT(*) OVER () AS total
    FROM night
),
median AS (
    SELECT AVG(first_minute_after_noon) AS minute_after_noon
    FROM ranked
    WHERE ordinal IN ((total + 1) / 2, (total + 2) / 2)
),
hour AS (
    SELECT minute_of_day / 60 AS hour, COUNT(*) AS plays FROM play GROUP BY minute_of_day / 60
)
SELECT (SELECT COUNT(*) FROM night) AS late_nights,
       (SELECT COUNT(*) FROM late) AS late_plays,
       (SELECT (CAST(ROUND(minute_after_noon) AS INTEGER) + 720) % 1440 FROM median) AS usual_bedtime_minute,
       (SELECT hour FROM hour ORDER BY plays DESC, hour LIMIT 1) AS favourite_hour,
       COALESCE((SELECT plays FROM hour ORDER BY plays DESC, hour LIMIT 1), 0) AS favourite_hour_plays;
