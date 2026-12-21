-- A playlist's present, playable items in the order its rules ask for.
-- :mode is playlist-rules order.mode. :seed fixes one shuffle permutation for
-- a sleep session: positions are ordered by (position + 1) * k mod 2^31-1,
-- a bijection for k in 1..2^31-2, so pass a large random seed.
WITH items AS (
    SELECT item.position,
           item.media_id,
           media.title,
           stats.last_start_us,
           COALESCE(stats.starts, 0) AS starts
    FROM playlist_item AS item
    JOIN media_item AS media ON media.media_id = item.media_id
    LEFT JOIN v_media_play_stats AS stats ON stats.media_id = item.media_id
    WHERE item.playlist_id = :playlist_id
      AND media.availability = 'present'
      AND media.probe_status <> 'unsupported'
)
SELECT position, media_id, title
FROM items
ORDER BY
    CASE WHEN :mode = 'unplayed_first' AND starts > 0 THEN 1 ELSE 0 END,
    CASE WHEN :mode = 'least_recently_played' THEN COALESCE(last_start_us, -1) ELSE 0 END,
    CASE WHEN :mode = 'shuffle' THEN ((position + 1) * (abs(:seed) % 2147483646 + 1)) % 2147483647 ELSE 0 END,
    position;
