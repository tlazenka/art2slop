-- Frecency for the home screen: how often and how recently each series and
-- file was started by hand, weighted towards this time of day.
--   * Each start counts by its age, in the buckets of Firefox's original
--     frecency: up to 4 days 100, 14 days 70, 31 days 50, 90 days 30, older 10.
--   * And by how near its local time of day is to now's (:end is now, and
--     now's local time of day is :end + :fallback_offset): within an hour in
--     full, within two hours at half, otherwise at a fifth.
--   * nearby is the share of the score from starts within an hour of now's
--     time of day; the app calls an item with half or more "usual around now".
-- At most :limit items, the highest score first, each with its starts, the
-- local days with a start, and when it was last started; for a series, its
-- latest episode started and whether that was finished, as suggest_watch.sql
-- gives them.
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
timed AS (
    SELECT id, name, properties, occurred_at, local_at,
           CASE WHEN occurred_at - LAG(occurred_at) OVER (ORDER BY occurred_at, id) <= 1800 THEN 0 ELSE 1 END AS opens
    FROM event
),
sessioned AS (
    SELECT id, name, properties, occurred_at, local_at,
           SUM(opens) OVER (ORDER BY occurred_at, id ROWS UNBOUNDED PRECEDING) AS session
    FROM timed
),
item AS (
    SELECT id, session, name, occurred_at, local_at,
           CASE WHEN json_type(properties, '$.series_name') = 'text' THEN 'series' ELSE 'file' END AS item_type,
           json_extract(properties, '$.series_name') AS series_name,
           json_extract(properties, '$.season') AS season,
           json_extract(properties, '$.episode') AS episode,
           json_extract(properties, '$.media_title') AS media_title,
           json_extract(properties, '$.media_kind') AS media_kind,
           json_extract(properties, '$.origin') AS origin
    FROM sessioned
    WHERE name IN ('play_episode', 'play_media', 'episode_finished', 'media_finished', 'playback_time')
),
keyed AS (
    SELECT *, CASE item_type WHEN 'series' THEN series_name ELSE media_title END AS item_name
    FROM item
    WHERE (item_type = 'series' AND length(trim(series_name)) > 0
           AND typeof(season) = 'integer' AND typeof(episode) = 'integer')
       OR (item_type = 'file' AND typeof(media_title) = 'text' AND length(trim(media_title)) > 0)
),
chosen AS (
    -- Starts by hand: autoplay runs on into the next item in library order,
    -- which says nothing about what the person wants. Older events, which do
    -- not record their origin, count.
    SELECT * FROM keyed
    WHERE name IN ('play_episode', 'play_media') AND COALESCE(origin, 'manual') <> 'autoplay'
),
episode_state AS (
    SELECT item_name AS series_name, season, episode,
           MAX(CASE WHEN name = 'play_episode' THEN occurred_at END) AS last_start,
           MAX(CASE WHEN name = 'episode_finished' THEN occurred_at END) AS last_finish
    FROM keyed
    WHERE item_type = 'series'
    GROUP BY item_name, season, episode
),
latest AS (
    SELECT series_name, season, episode, last_start, last_finish,
           ROW_NUMBER() OVER (PARTITION BY series_name ORDER BY last_start DESC, season DESC, episode DESC) AS recency
    FROM episode_state
    WHERE last_start IS NOT NULL
),
clock AS (
    SELECT CAST(strftime('%H', :end + :fallback_offset, 'unixepoch') AS INTEGER) * 60
             + CAST(strftime('%M', :end + :fallback_offset, 'unixepoch') AS INTEGER) AS minute
),
weighed AS (
    SELECT chosen.item_type, chosen.item_name, chosen.media_kind, chosen.occurred_at,
           date(chosen.local_at, 'unixepoch') AS local_day,
           CASE WHEN :end - chosen.occurred_at <= 345600 THEN 100
                WHEN :end - chosen.occurred_at <= 1209600 THEN 70
                WHEN :end - chosen.occurred_at <= 2678400 THEN 50
                WHEN :end - chosen.occurred_at <= 7776000 THEN 30
                ELSE 10 END AS recency,
           MIN(ABS(CAST(strftime('%H', chosen.local_at, 'unixepoch') AS INTEGER) * 60
                   + CAST(strftime('%M', chosen.local_at, 'unixepoch') AS INTEGER) - clock.minute),
               1440 - ABS(CAST(strftime('%H', chosen.local_at, 'unixepoch') AS INTEGER) * 60
                          + CAST(strftime('%M', chosen.local_at, 'unixepoch') AS INTEGER) - clock.minute)) AS distance
    FROM chosen, clock
),
scored AS (
    SELECT item_type, item_name,
           MAX(CASE WHEN media_kind = 'audio' THEN 'audio' WHEN media_kind IS NOT NULL THEN 'video' END) AS media_kind,
           SUM(recency * CASE WHEN distance <= 60 THEN 1.0 WHEN distance <= 120 THEN 0.5 ELSE 0.2 END) AS score,
           SUM(CASE WHEN distance <= 60 THEN recency ELSE 0 END) AS near_points,
           COUNT(*) AS starts,
           COUNT(DISTINCT local_day) AS days,
           MAX(occurred_at) AS last_at
    FROM weighed
    GROUP BY item_type, item_name
)
SELECT scored.item_type, scored.item_name, scored.media_kind, scored.score,
       scored.near_points / scored.score AS nearby, scored.starts, scored.days, scored.last_at,
       latest.season, latest.episode,
       CASE WHEN latest.series_name IS NULL THEN NULL
            WHEN latest.last_finish >= latest.last_start THEN 1 ELSE 0 END AS finished
FROM scored
LEFT JOIN latest ON scored.item_type = 'series' AND latest.series_name = scored.item_name AND latest.recency = 1
ORDER BY scored.score DESC, scored.last_at DESC, scored.item_type, scored.item_name
LIMIT :limit;
