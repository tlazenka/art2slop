-- Derived facts shared by the named queries. Each view states one definition
-- (a listening interval, a sleep session, a sleep onset) so that Wrapped,
-- suggestions and notifications cannot disagree about it.

-- Video events with their common parameters pivoted out of ga_event_param.
CREATE VIEW v_video_event AS
SELECT event.event_id,
       event.event_name,
       event.event_timestamp,
       event.event_bundle_sequence_id,
       event.device_time_zone_offset_seconds AS tz_offset_seconds,
       (SELECT string_value FROM ga_event_param WHERE event_id = event.event_id AND key = 'media_id') AS media_id,
       (SELECT string_value FROM ga_event_param WHERE event_id = event.event_id AND key = 'video_title') AS video_title,
       (SELECT string_value FROM ga_event_param WHERE event_id = event.event_id AND key = 'sleep_session_id') AS sleep_session_id,
       COALESCE((SELECT int_value FROM ga_event_param WHERE event_id = event.event_id AND key = 'listening_time_msec'), 0) AS listening_time_msec
FROM ga_event AS event
WHERE event.event_name IN ('video_start', 'video_resume', 'video_progress', 'video_complete', 'video_stop');

-- One row per sleep_session_start. A "sleep night" is the local calendar day
-- of (start - 12 hours): a session at 01:30 belongs to the previous evening.
CREATE VIEW v_sleep_session AS
SELECT session_param.string_value AS sleep_session_id,
       start_event.event_id AS start_event_id,
       start_event.event_timestamp AS start_us,
       start_event.device_time_zone_offset_seconds AS tz_offset_seconds,
       (start_event.event_timestamp / 1000000 + start_event.device_time_zone_offset_seconds - 43200) / 86400 AS sleep_night,
       (SELECT string_value FROM ga_event_param WHERE event_id = start_event.event_id AND key = 'playlist_id') AS playlist_id,
       (SELECT string_value FROM ga_event_param WHERE event_id = start_event.event_id AND key = 'start_trigger') AS start_trigger,
       end_event.event_timestamp AS end_us,
       (SELECT string_value FROM ga_event_param WHERE event_id = end_event.event_id AND key = 'end_reason') AS end_reason,
       (SELECT int_value FROM ga_event_param WHERE event_id = end_event.event_id AND key = 'items_played') AS items_played,
       (SELECT int_value FROM ga_event_param WHERE event_id = end_event.event_id AND key = 'listening_time_msec') AS listening_time_msec
FROM ga_event AS start_event
JOIN ga_event_param AS session_param
  ON session_param.event_id = start_event.event_id AND session_param.key = 'sleep_session_id'
LEFT JOIN ga_event AS end_event
  ON end_event.event_id = (
      SELECT candidate.event_id
      FROM ga_event AS candidate
      JOIN ga_event_param AS candidate_session
        ON candidate_session.event_id = candidate.event_id
       AND candidate_session.key = 'sleep_session_id'
       AND candidate_session.string_value = session_param.string_value
      WHERE candidate.event_name = 'sleep_session_end'
      ORDER BY candidate.event_bundle_sequence_id
      LIMIT 1
  )
WHERE start_event.event_name = 'sleep_session_start';

-- Sleep onset after a session start: the first asleep sample that ends after
-- the start and begins within four hours of it. minutes_to_sleep is 0 when
-- the listener was already asleep. The media is the one started or resumed
-- most recently at or before onset in that session.
CREATE VIEW v_sleep_onset AS
WITH onset AS (
    SELECT session.sleep_session_id,
           session.start_us,
           session.sleep_night,
           MIN(CASE WHEN sample.start_us > session.start_us THEN sample.start_us ELSE session.start_us END) AS onset_us
    FROM v_sleep_session AS session
    JOIN sleep_sample AS sample
      ON sample.stage IN ('asleep_unspecified', 'asleep_core', 'asleep_deep', 'asleep_rem')
     AND sample.end_us > session.start_us
     AND sample.start_us < session.start_us + 14400000000
    GROUP BY session.sleep_session_id, session.start_us, session.sleep_night
)
SELECT onset.sleep_session_id,
       onset.start_us,
       onset.sleep_night,
       onset.onset_us,
       (onset.onset_us - onset.start_us) / 60000000 AS minutes_to_sleep,
       (SELECT video.media_id
        FROM v_video_event AS video
        WHERE video.sleep_session_id = onset.sleep_session_id
          AND video.event_name IN ('video_start', 'video_resume')
          AND video.event_timestamp <= onset.onset_us
        ORDER BY video.event_bundle_sequence_id DESC
        LIMIT 1) AS media_id
FROM onset;

-- Per-media sleep effect: nights on which this media was playing at onset.
CREATE VIEW v_media_sleep_effect AS
SELECT media_id,
       COUNT(*) AS nights,
       AVG(minutes_to_sleep) AS average_minutes_to_sleep,
       MIN(minutes_to_sleep) AS fastest_minutes_to_sleep
FROM v_sleep_onset
WHERE media_id IS NOT NULL
GROUP BY media_id;

-- Submitted searches.
CREATE VIEW v_search_event AS
SELECT event.event_id,
       event.event_timestamp,
       event.event_bundle_sequence_id,
       param.string_value AS search_term
FROM ga_event AS event
JOIN ga_event_param AS param ON param.event_id = event.event_id AND param.key = 'search_term'
WHERE event.event_name = 'search';

-- Lifetime playback facts per media item.
CREATE VIEW v_media_play_stats AS
SELECT media_id,
       SUM(CASE WHEN event_name = 'video_start' THEN 1 ELSE 0 END) AS starts,
       SUM(CASE WHEN event_name = 'video_complete' THEN 1 ELSE 0 END) AS completions,
       MAX(CASE WHEN event_name IN ('video_start', 'video_resume') THEN event_timestamp END) AS last_start_us,
       SUM(listening_time_msec) AS listening_time_msec
FROM v_video_event
WHERE media_id IS NOT NULL
GROUP BY media_id;
