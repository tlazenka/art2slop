SELECT session.sleep_session_id,
       session.start_us,
       session.end_us,
       session.end_reason,
       session.items_played,
       session.listening_time_msec,
       onset.onset_us,
       onset.minutes_to_sleep,
       onset.media_id AS onset_media_id
FROM v_sleep_session AS session
LEFT JOIN v_sleep_onset AS onset ON onset.sleep_session_id = session.sleep_session_id
ORDER BY session.start_us DESC, session.sleep_session_id
LIMIT :limit;
