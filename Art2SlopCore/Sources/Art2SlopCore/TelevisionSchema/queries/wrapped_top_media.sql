-- Most-listened videos in the period. Titles survive deleted files through
-- the last recorded video_title.
SELECT video.media_id,
       COALESCE(
           media.title,
           (SELECT latest.video_title
            FROM v_video_event AS latest
            WHERE latest.media_id = video.media_id AND latest.video_title IS NOT NULL
            ORDER BY latest.event_bundle_sequence_id DESC
            LIMIT 1)
       ) AS title,
       SUM(video.listening_time_msec) AS listening_time_msec,
       SUM(CASE WHEN video.event_name = 'video_start' THEN 1 ELSE 0 END) AS starts
FROM v_video_event AS video
LEFT JOIN media_item AS media ON media.media_id = video.media_id
WHERE video.event_timestamp >= :start_us
  AND video.event_timestamp < :end_us
  AND video.media_id IS NOT NULL
GROUP BY video.media_id
HAVING SUM(video.listening_time_msec) > 0
ORDER BY listening_time_msec DESC, starts DESC, title, video.media_id
LIMIT :limit;
