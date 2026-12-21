-- Episodes, videos and audio by measured playing time, then by plays. An
-- episode is identified by series, season and episode; a file by its title.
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
    SELECT name,
           CASE WHEN json_type(properties, '$.series_name') = 'text' THEN 'episode' ELSE 'file' END AS item_type,
           json_extract(properties, '$.series_name') AS series_name,
           json_extract(properties, '$.season') AS season,
           json_extract(properties, '$.episode') AS episode,
           json_extract(properties, '$.media_title') AS media_title,
           json_extract(properties, '$.media_kind') AS media_kind,
           CASE WHEN name = 'playback_time' AND json_type(properties, '$.seconds') IN ('integer', 'real')
                     AND json_extract(properties, '$.seconds') > 0
                THEN json_extract(properties, '$.seconds') ELSE 0 END AS seconds
    FROM event
    WHERE name IN ('play_episode', 'play_media', 'episode_finished', 'media_finished', 'playback_time')
),
keyed AS (
    SELECT *,
           CASE item_type
               WHEN 'episode' THEN printf('%s S%02dE%02d', series_name, season, episode)
               ELSE media_title
           END AS title
    FROM item
    WHERE (item_type = 'episode' AND typeof(season) = 'integer' AND typeof(episode) = 'integer')
       OR (item_type = 'file' AND typeof(media_title) = 'text' AND length(trim(media_title)) > 0)
)
SELECT title, item_type, series_name, season, episode,
       MAX(CASE WHEN media_kind = 'audio' THEN 'audio' WHEN media_kind IS NOT NULL THEN 'video' END) AS media_kind,
       SUM(name IN ('play_episode', 'play_media')) AS plays,
       SUM(name IN ('episode_finished', 'media_finished')) AS finishes,
       SUM(seconds) AS seconds
FROM keyed
GROUP BY item_type, title
HAVING SUM(name IN ('play_episode', 'play_media')) > 0 OR SUM(seconds) > 0
ORDER BY seconds DESC, plays DESC, title, item_type
LIMIT :limit;
