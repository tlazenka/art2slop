-- What has ever been played, for the home screen's New: each series with an
-- episode started or played, and each file by title. The app runs it over
-- all time, and treats a series or file it does not list as never played.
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
played AS (
    SELECT item_type,
           CASE WHEN item_type = 'episode' THEN series_name END AS series_name,
           CASE WHEN item_type = 'file' THEN media_title END AS media_title,
           occurred_at
    FROM keyed
    WHERE name IN ('play_episode', 'play_media', 'playback_time')
)
SELECT item_type, series_name, media_title, MAX(occurred_at) AS last_at
FROM played
GROUP BY item_type, series_name, media_title
ORDER BY last_at DESC, item_type, series_name, media_title
LIMIT :limit;
