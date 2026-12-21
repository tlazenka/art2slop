-- Videos most often playing when sleep began, ranked by average minutes from
-- session start to sleep onset. Needs HealthKit sleep samples.
SELECT onset.media_id,
       COALESCE(
           media.title,
           (SELECT latest.video_title
            FROM v_video_event AS latest
            WHERE latest.media_id = onset.media_id AND latest.video_title IS NOT NULL
            ORDER BY latest.event_bundle_sequence_id DESC
            LIMIT 1)
       ) AS title,
       COUNT(*) AS nights,
       ROUND(AVG(onset.minutes_to_sleep), 1) AS average_minutes_to_sleep
FROM v_sleep_onset AS onset
LEFT JOIN media_item AS media ON media.media_id = onset.media_id
WHERE onset.start_us >= :start_us
  AND onset.start_us < :end_us
  AND onset.media_id IS NOT NULL
GROUP BY onset.media_id
HAVING COUNT(*) >= :minimum_nights
ORDER BY average_minutes_to_sleep, nights DESC, title, onset.media_id
LIMIT :limit;
