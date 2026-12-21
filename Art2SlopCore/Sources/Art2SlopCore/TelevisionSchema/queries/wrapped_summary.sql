-- Wrapped totals for [:start_us, :end_us). Listening time is the sum of the
-- measured listening_time_msec on video events, not elapsed wall time.
-- Active days are GA4 event_date values (the device's local date).
SELECT
    (SELECT COUNT(*) FROM ga_event
     WHERE event_timestamp >= :start_us AND event_timestamp < :end_us) AS total_events,
    (SELECT COUNT(DISTINCT event_date) FROM ga_event
     WHERE event_timestamp >= :start_us AND event_timestamp < :end_us) AS active_days,
    (SELECT COALESCE(SUM(listening_time_msec), 0) FROM v_video_event
     WHERE event_timestamp >= :start_us AND event_timestamp < :end_us) AS listening_time_msec,
    (SELECT COUNT(*) FROM ga_event
     WHERE event_name = 'video_start' AND event_timestamp >= :start_us AND event_timestamp < :end_us) AS videos_started,
    (SELECT COUNT(*) FROM ga_event
     WHERE event_name = 'video_complete' AND event_timestamp >= :start_us AND event_timestamp < :end_us) AS videos_completed,
    (SELECT COUNT(DISTINCT media_id) FROM v_video_event
     WHERE event_name = 'video_start' AND event_timestamp >= :start_us AND event_timestamp < :end_us) AS distinct_videos,
    (SELECT COUNT(*) FROM v_sleep_session
     WHERE start_us >= :start_us AND start_us < :end_us) AS sleep_sessions,
    (SELECT COUNT(*) FROM ga_event
     WHERE event_name = 'search' AND event_timestamp >= :start_us AND event_timestamp < :end_us) AS searches,
    (SELECT MIN(event_timestamp) FROM ga_event
     WHERE event_timestamp >= :start_us AND event_timestamp < :end_us) AS first_event_us,
    (SELECT MAX(event_timestamp) FROM ga_event
     WHERE event_timestamp >= :start_us AND event_timestamp < :end_us) AS last_event_us;
