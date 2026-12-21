-- Decides the clamped timestamp and GA session for the next event. A clock
-- that moved backwards is clamped to the latest stored event. A session
-- starts with the first event and after more than 30 minutes without
-- events; ga_session_id is the session's start in Unix seconds.
WITH last_event AS (
    SELECT event_timestamp
    FROM ga_event
    ORDER BY event_bundle_sequence_id DESC
    LIMIT 1
),
last_session AS (
    SELECT session_id.int_value AS ga_session_id,
           session_number.int_value AS ga_session_number
    FROM ga_event AS event
    JOIN ga_event_param AS session_id
      ON session_id.event_id = event.event_id AND session_id.key = 'ga_session_id'
    JOIN ga_event_param AS session_number
      ON session_number.event_id = event.event_id AND session_number.key = 'ga_session_number'
    ORDER BY event.event_bundle_sequence_id DESC
    LIMIT 1
),
clock AS (
    SELECT MAX(:event_timestamp, COALESCE((SELECT event_timestamp FROM last_event), 0)) AS event_timestamp,
           (SELECT event_timestamp FROM last_event) AS last_timestamp
),
decision AS (
    SELECT clock.event_timestamp,
           CASE
               WHEN last_session.ga_session_id IS NULL
                 OR clock.last_timestamp IS NULL
                 OR clock.event_timestamp - clock.last_timestamp > 1800000000
               THEN 1 ELSE 0
           END AS starts_session,
           last_session.ga_session_id AS previous_session_id,
           last_session.ga_session_number AS previous_session_number
    FROM clock
    LEFT JOIN last_session ON 1 = 1
)
SELECT event_timestamp,
       starts_session,
       CASE WHEN starts_session = 1 THEN event_timestamp / 1000000 ELSE previous_session_id END AS ga_session_id,
       CASE WHEN starts_session = 1 THEN COALESCE(previous_session_number, 0) + 1 ELSE previous_session_number END AS ga_session_number
FROM decision;
