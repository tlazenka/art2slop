-- Earlier searches, for the search field's suggestions: each term's uses and
-- when it was last used, the most recent first. Letter case and surrounding
-- spaces do not matter; the result shows the latest spelling, and found_said
-- is whether that latest search found something said (its
-- transcript_result_count), or NULL where the count was not recorded. A term
-- whose matches are only in transcripts is kept by that, since titles alone
-- would not find it.
WITH event AS (
    -- The shared base of every Wrapped query: Wrapped's events in
    -- [:start, :end), each placed in the local time it happened. Television
    -- Blaster records the device's UTC offset with every event; older events
    -- use :fallback_offset. Naming the events lets SQLite use the log's
    -- (event, occurred_at) index and skips other apps' events.
    SELECT id, event AS name, properties, occurred_at,
           occurred_at + COALESCE(json_extract(properties, '$.utc_offset'), :fallback_offset) AS local_at
    FROM analytics
    WHERE event IN ('play_episode', 'play_media', 'episode_finished', 'media_finished', 'playback_time', 'search')
      AND occurred_at >= :start AND occurred_at < :end
),
term AS (
    SELECT trim(json_extract(properties, '$.search_term')) AS term, occurred_at,
           json_extract(properties, '$.transcript_result_count') AS said_count
    FROM event
    WHERE name = 'search' AND json_type(properties, '$.search_term') = 'text'
)
SELECT term, COUNT(*) AS uses, MAX(occurred_at) AS last_used_at,
       CASE WHEN typeof(said_count) NOT IN ('integer', 'real') THEN NULL
            WHEN said_count > 0 THEN 1 ELSE 0 END AS found_said
FROM term
WHERE length(term) > 0
GROUP BY term COLLATE NOCASE
ORDER BY last_used_at DESC, uses DESC, term COLLATE NOCASE
LIMIT :limit;
