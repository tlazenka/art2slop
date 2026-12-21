-- What to play now. Each present, playable video gets additive scores whose
-- largest positive part, in this precedence, is the stated reason:
--   resume             30  saved position more than 30 s before the end
--   next_episode       25  follows the most recently completed episode
--   helps_you_sleep    20  playing at onset on 2+ nights, average <= 20 min
--   usual_at_this_time 4 per start within an hour of this local hour in the
--                          last 90 days, at most 20
--   new                10  never started
--   (penalty)         -15  completed and started again in the last 18 hours
WITH clock AS (
    SELECT :now_us AS now_us,
           ((:now_us / 1000000 + :tz_offset_seconds) % 86400 + 86400) % 86400 / 3600 AS local_hour
),
candidates AS (
    SELECT media.media_id,
           media.title,
           media.duration_ms,
           progress.position_ms,
           stats.starts,
           stats.completions,
           stats.last_start_us,
           effect.nights AS sleep_nights,
           effect.average_minutes_to_sleep
    FROM media_item AS media
    LEFT JOIN media_progress AS progress ON progress.media_id = media.media_id
    LEFT JOIN v_media_play_stats AS stats ON stats.media_id = media.media_id
    LEFT JOIN v_media_sleep_effect AS effect ON effect.media_id = media.media_id
    WHERE media.availability = 'present'
      AND media.probe_status <> 'unsupported'
),
hourly AS (
    SELECT video.media_id, COUNT(*) AS starts_near_hour
    FROM v_video_event AS video
    CROSS JOIN clock
    WHERE video.event_name = 'video_start'
      AND video.event_timestamp >= clock.now_us - 7776000000000
      AND video.event_timestamp < clock.now_us
      AND ((((video.event_timestamp / 1000000 + video.tz_offset_seconds) % 86400 + 86400) % 86400 / 3600)
           - clock.local_hour + 24) % 24 IN (0, 1, 23)
    GROUP BY video.media_id
),
last_completed AS (
    SELECT media.series_name,
           media.season_number,
           media.episode_number,
           ROW_NUMBER() OVER (
               PARTITION BY media.series_name
               ORDER BY completed.event_bundle_sequence_id DESC
           ) AS recency
    FROM v_video_event AS completed
    JOIN media_item AS media ON media.media_id = completed.media_id
    WHERE completed.event_name = 'video_complete'
      AND media.series_name IS NOT NULL
),
next_episodes AS (
    SELECT (
        SELECT candidate.media_id
        FROM media_item AS candidate
        WHERE candidate.series_name = last_completed.series_name
          AND candidate.availability = 'present'
          AND candidate.probe_status <> 'unsupported'
          AND (candidate.season_number > last_completed.season_number
               OR (candidate.season_number = last_completed.season_number
                   AND candidate.episode_number > last_completed.episode_number))
        ORDER BY candidate.season_number, candidate.episode_number
        LIMIT 1
    ) AS media_id
    FROM last_completed
    WHERE last_completed.recency = 1
),
scored AS (
    SELECT candidates.media_id,
           candidates.title,
           CASE
               WHEN COALESCE(candidates.position_ms, 0) > 0
                AND (candidates.duration_ms IS NULL OR candidates.position_ms < candidates.duration_ms - 30000)
               THEN 30 ELSE 0
           END AS resume_score,
           CASE
               WHEN candidates.media_id IN (SELECT media_id FROM next_episodes WHERE media_id IS NOT NULL)
               THEN 25 ELSE 0
           END AS next_episode_score,
           CASE
               WHEN candidates.sleep_nights >= 2 AND candidates.average_minutes_to_sleep <= 20
               THEN 20 ELSE 0
           END AS sleep_score,
           MIN(COALESCE((SELECT starts_near_hour FROM hourly WHERE hourly.media_id = candidates.media_id), 0), 5) * 4
               AS habit_score,
           CASE WHEN COALESCE(candidates.starts, 0) = 0 THEN 10 ELSE 0 END AS new_score,
           CASE
               WHEN candidates.last_start_us >= (SELECT now_us FROM clock) - 64800000000
                AND COALESCE(candidates.completions, 0) > 0
               THEN -15 ELSE 0
           END AS recent_penalty
    FROM candidates
)
SELECT media_id,
       title,
       resume_score + next_episode_score + sleep_score + habit_score + new_score + recent_penalty AS score,
       CASE
           WHEN resume_score > 0 THEN 'resume'
           WHEN next_episode_score > 0 THEN 'next_episode'
           WHEN sleep_score > 0 THEN 'helps_you_sleep'
           WHEN habit_score > 0 THEN 'usual_at_this_time'
           WHEN new_score > 0 THEN 'new'
           ELSE 'library'
       END AS reason
FROM scored
ORDER BY score DESC, title, media_id
LIMIT :limit;
