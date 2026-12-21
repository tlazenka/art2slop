-- Fun local notifications that may be scheduled now, best first. The SQL
-- applies the notification-preferences document (enabled categories, quiet
-- hours, daily limit) and the once-only candidate keys; Swift writes the
-- copy and schedules UNNotificationRequests, then records them with
-- statements/notification_record.sql.
--
-- :default_preferences_json is the bundled defaults/notification-preferences.json,
-- used until the listener saves preferences. Device context arrives as
-- :battery_percent (0-100, or -1 when unknown) and :is_charging (1, 0, or -1).
WITH clock AS (
    SELECT :now_us AS now_us,
           ((:now_us / 1000000 + :tz_offset_seconds) % 86400 + 86400) % 86400 / 60 AS local_minute,
           (:now_us / 1000000 + :tz_offset_seconds) / 86400 AS local_day,
           (:now_us / 1000000 + :tz_offset_seconds - 43200) / 86400 AS tonight
),
preferences AS (
    SELECT COALESCE(
               (SELECT body_json FROM settings_document
                WHERE schema_id = 'urn:televisionblaster:notification-preferences:1'),
               :default_preferences_json
           ) AS body
),
policy AS (
    SELECT json_extract(body, '$.enabled') AS enabled,
           json_extract(body, '$.quietHours.start.hour') * 60 + json_extract(body, '$.quietHours.start.minute') AS quiet_start,
           json_extract(body, '$.quietHours.end.hour') * 60 + json_extract(body, '$.quietHours.end.minute') AS quiet_end,
           json_extract(body, '$.maxPerDay') AS max_per_day
    FROM preferences
),
enabled_category AS (
    SELECT category.value AS category
    FROM preferences, json_each(preferences.body, '$.categories') AS category
),
gate AS (
    SELECT CASE
               WHEN policy.enabled IS NOT 1 THEN 0
               WHEN policy.quiet_start = policy.quiet_end THEN 1
               WHEN policy.quiet_start < policy.quiet_end
                    AND clock.local_minute >= policy.quiet_start AND clock.local_minute < policy.quiet_end THEN 0
               WHEN policy.quiet_start > policy.quiet_end
                    AND (clock.local_minute >= policy.quiet_start OR clock.local_minute < policy.quiet_end) THEN 0
               ELSE 1
           END AS open,
           MAX(policy.max_per_day - (
               SELECT COUNT(*) FROM notification_log
               WHERE (notification_log.scheduled_for_us / 1000000 + :tz_offset_seconds) / 86400 = clock.local_day
           ), 0) AS remaining
    FROM policy, clock
),
recent_bedtimes AS (
    SELECT (((start_us / 1000000 + tz_offset_seconds) % 86400 + 86400) % 86400 / 60 + 720) % 1440 AS minute_after_noon
    FROM v_sleep_session, clock
    WHERE start_us >= clock.now_us - 2592000000000 AND start_us < clock.now_us
),
ordered_bedtimes AS (
    SELECT minute_after_noon,
           ROW_NUMBER() OVER (ORDER BY minute_after_noon) AS ordinal,
           COUNT(*) OVER () AS total
    FROM recent_bedtimes
),
usual_bedtime AS (
    SELECT CAST(ROUND(AVG(minute_after_noon)) AS INTEGER) AS minute_after_noon
    FROM ordered_bedtimes
    WHERE total >= 3 AND ordinal IN ((total + 1) / 2, (total + 2) / 2)
),
past_nights AS (
    SELECT DISTINCT sleep_night
    FROM v_sleep_session, clock
    WHERE sleep_night < clock.tonight
),
islands AS (
    SELECT sleep_night, sleep_night - ROW_NUMBER() OVER (ORDER BY sleep_night) AS island
    FROM past_nights
),
current_streak AS (
    SELECT COUNT(*) AS nights
    FROM islands
    WHERE island = (SELECT island FROM islands, clock WHERE islands.sleep_night = clock.tonight - 1)
),
candidate AS (
    SELECT 'bedtime_nudge' AS category,
           'bedtime_nudge:' || clock.tonight AS candidate_key,
           1 AS priority,
           NULL AS subject_id,
           CASE WHEN :battery_percent BETWEEN 0 AND 29 AND :is_charging = 0 THEN 'plug_in' ELSE 'wind_down' END AS variant,
           (usual_bedtime.minute_after_noon + 720) % 1440 AS detail_int
    FROM clock, usual_bedtime
    WHERE usual_bedtime.minute_after_noon IS NOT NULL
      AND (clock.local_minute + 720) % 1440 BETWEEN usual_bedtime.minute_after_noon - 30 AND usual_bedtime.minute_after_noon
      AND NOT EXISTS (SELECT 1 FROM v_sleep_session WHERE v_sleep_session.sleep_night = clock.tonight)

    UNION ALL
    SELECT 'streak',
           'streak:' || clock.tonight,
           2,
           NULL,
           'nights',
           current_streak.nights
    FROM clock, current_streak
    WHERE current_streak.nights >= 3

    UNION ALL
    SELECT 'sleep_insight',
           'sleep_insight:' || best.media_id || ':' || (clock.local_day / 7),
           3,
           best.media_id,
           'fastest',
           CAST(ROUND(best.average_minutes_to_sleep) AS INTEGER)
    FROM clock,
         (SELECT media_id, average_minutes_to_sleep
          FROM v_media_sleep_effect
          WHERE nights >= 2 AND average_minutes_to_sleep <= 20
            AND media_id IN (SELECT media_id FROM media_item WHERE availability = 'present')
          ORDER BY average_minutes_to_sleep, nights DESC, media_id
          LIMIT 1) AS best

    UNION ALL
    SELECT 'transcript_fun_fact',
           'transcript_fun_fact:' || summary.media_id,
           4,
           summary.media_id,
           'fun_fact',
           NULL
    FROM media_summary AS summary, clock
    WHERE summary.kind = 'fun_fact'
      AND summary.created_us >= clock.now_us - 604800000000

    UNION ALL
    SELECT 'new_media_ready',
           'new_media_ready:' || media.media_id,
           5,
           media.media_id,
           'transcribed',
           NULL
    FROM media_item AS media
    JOIN transcript ON transcript.media_id = media.media_id AND transcript.status = 'complete'
    CROSS JOIN clock
    WHERE media.availability = 'present'
      AND media.added_us >= clock.now_us - 259200000000
      AND transcript.created_us >= clock.now_us - 86400000000

    UNION ALL
    SELECT 'wrapped_ready',
           'wrapped_ready:' || strftime('%Y%m', clock.now_us / 1000000 + :tz_offset_seconds, 'unixepoch', 'start of month', '-1 month'),
           6,
           NULL,
           'month',
           NULL
    FROM clock
    WHERE strftime('%d', clock.now_us / 1000000 + :tz_offset_seconds, 'unixepoch') = '01'
      AND EXISTS (
          SELECT 1 FROM v_sleep_session
          WHERE strftime('%Y%m', start_us / 1000000 + tz_offset_seconds, 'unixepoch')
              = strftime('%Y%m', clock.now_us / 1000000 + :tz_offset_seconds, 'unixepoch', 'start of month', '-1 month')
      )
)
SELECT candidate.category,
       candidate.candidate_key,
       candidate.priority,
       candidate.subject_id,
       candidate.variant,
       candidate.detail_int
FROM candidate
CROSS JOIN gate
WHERE gate.open = 1
  AND candidate.category IN (SELECT category FROM enabled_category)
  AND candidate.candidate_key NOT IN (SELECT candidate_key FROM notification_log)
ORDER BY candidate.priority, candidate.candidate_key
LIMIT (SELECT remaining FROM gate);
