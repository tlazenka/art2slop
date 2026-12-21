-- Searches by how often they were submitted. Letter case and surrounding
-- spaces do not matter; the result shows the most recent spelling, because
-- SQLite takes a bare column from the row that holds the group's MAX().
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
    SELECT trim(json_extract(properties, '$.search_term')) AS term, occurred_at
    FROM event
    WHERE name = 'search' AND json_type(properties, '$.search_term') = 'text'
)
SELECT term, COUNT(*) AS uses, MAX(occurred_at) AS last_used_at
FROM term
WHERE length(term) > 0
GROUP BY term COLLATE NOCASE
ORDER BY uses DESC, last_used_at DESC, term COLLATE NOCASE
LIMIT :limit;
