-- Watch suggestions from the log, for the home screen. An item is an
-- episode (series, season, episode) or a file (its title); the app finds
-- each in its library, leaves out what it no longer has, and decides from
-- the saved position whether there is anything left to resume.
--   resume: started since it was last finished, the most recent first.
--   next:   each series' most recently finished episode, for the app to
--           find the one after it.
-- At most :limit rows of each, resume first, then next. What is usual at
-- this time of day comes from suggest_frecency.sql.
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
item AS (
    SELECT id, name, occurred_at, local_at,
           CASE WHEN json_type(properties, '$.series_name') = 'text' THEN 'episode' ELSE 'file' END AS item_type,
           json_extract(properties, '$.series_name') AS series_name,
           json_extract(properties, '$.season') AS season,
           json_extract(properties, '$.episode') AS episode,
           json_extract(properties, '$.media_title') AS media_title,
           json_extract(properties, '$.media_kind') AS media_kind
    FROM event
    WHERE name IN ('play_episode', 'play_media', 'episode_finished', 'media_finished', 'playback_time')
),
keyed AS (
    SELECT * FROM item
    WHERE (item_type = 'episode' AND typeof(season) = 'integer' AND typeof(episode) = 'integer')
       OR (item_type = 'file' AND typeof(media_title) = 'text' AND length(trim(media_title)) > 0)
),
per_item AS (
    SELECT item_type, series_name, season, episode, media_title,
           MAX(CASE WHEN media_kind = 'audio' THEN 'audio' WHEN media_kind IS NOT NULL THEN 'video' END) AS media_kind,
           MAX(CASE WHEN name IN ('play_episode', 'play_media') THEN occurred_at END) AS last_start,
           MAX(CASE WHEN name IN ('episode_finished', 'media_finished') THEN occurred_at END) AS last_finish
    FROM keyed
    GROUP BY item_type, series_name, season, episode, media_title
),
resume AS (
    SELECT 'resume' AS reason, item_type, series_name, season, episode, media_title, media_kind,
           last_start AS last_at, 0 AS finished
    FROM per_item
    WHERE last_start IS NOT NULL AND (last_finish IS NULL OR last_finish < last_start)
),
finished AS (
    SELECT series_name, season, episode, last_finish,
           ROW_NUMBER() OVER (PARTITION BY series_name ORDER BY last_finish DESC, season DESC, episode DESC) AS recency
    FROM per_item
    WHERE item_type = 'episode' AND last_finish IS NOT NULL
),
next AS (
    SELECT 'next' AS reason, 'episode' AS item_type, series_name, season, episode, NULL AS media_title,
           NULL AS media_kind, last_finish AS last_at, 1 AS finished
    FROM finished
    WHERE recency = 1
),
suggestion AS (
    SELECT * FROM resume
    UNION ALL SELECT * FROM next
),
ranked AS (
    SELECT *, ROW_NUMBER() OVER (PARTITION BY reason ORDER BY last_at DESC,
                                 series_name, season, episode, media_title) AS rank
    FROM suggestion
)
SELECT reason, item_type, series_name, season, episode, media_title, media_kind, last_at, finished
FROM ranked
WHERE rank <= :limit
ORDER BY CASE reason WHEN 'resume' THEN 0 ELSE 1 END, rank;
