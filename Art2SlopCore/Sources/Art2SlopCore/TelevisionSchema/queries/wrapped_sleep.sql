-- Sleep-session nights, streaks and typical bedtime for sessions starting in
-- the period. A streak is a run of consecutive sleep nights (see
-- v_sleep_session). Bedtime is the median local start time, computed as
-- minutes after noon so that 23:30 and 00:30 are neighbours; with an even
-- count the two middle values are averaged and rounded half away from zero.
WITH sessions AS (
    SELECT sleep_night,
           ((start_us / 1000000 + tz_offset_seconds) % 86400 + 86400) % 86400 / 60 AS local_minute
    FROM v_sleep_session
    WHERE start_us >= :start_us AND start_us < :end_us
),
nights AS (
    SELECT DISTINCT sleep_night FROM sessions
),
islands AS (
    SELECT sleep_night,
           sleep_night - ROW_NUMBER() OVER (ORDER BY sleep_night) AS island
    FROM nights
),
streaks AS (
    SELECT island, COUNT(*) AS nights, MAX(sleep_night) AS last_night
    FROM islands
    GROUP BY island
),
bedtimes AS (
    SELECT (local_minute + 720) % 1440 AS minute_after_noon,
           ROW_NUMBER() OVER (ORDER BY (local_minute + 720) % 1440) AS ordinal,
           COUNT(*) OVER () AS total
    FROM sessions
),
median AS (
    SELECT AVG(minute_after_noon) AS minute_after_noon
    FROM bedtimes
    WHERE ordinal IN ((total + 1) / 2, (total + 2) / 2)
)
SELECT (SELECT COUNT(*) FROM nights) AS nights,
       COALESCE((SELECT MAX(nights) FROM streaks), 0) AS longest_streak_nights,
       COALESCE((SELECT nights FROM streaks ORDER BY last_night DESC LIMIT 1), 0) AS latest_streak_nights,
       (SELECT (CAST(ROUND(minute_after_noon) AS INTEGER) + 720) % 1440 FROM median) AS median_bedtime_minute;
