-- Use the line under the playhead. In a gap prefer the closest line,
-- breaking a tie in favor of the one already heard.
WITH anchor AS (
    SELECT s.media_id, s.ordinal
    FROM media_item AS m
    JOIN transcript AS t ON t.media_id = m.media_id AND t.status = 'complete'
    JOIN transcript_segment AS s ON s.media_id = t.media_id
    WHERE m.relative_path = :relative_path
      AND m.availability = 'present' AND m.probe_status = 'playable'
      AND COALESCE(m.has_video, 1) = 1
    ORDER BY MAX(s.start_ms - :time_ms, :time_ms - s.end_ms, 0),
             s.start_ms > :time_ms, s.start_ms DESC, s.ordinal
    LIMIT 1
)
SELECT n.ordinal - a.ordinal AS distance, n.text
FROM anchor AS a
JOIN transcript_segment AS n ON n.media_id = a.media_id
    AND n.ordinal BETWEEN a.ordinal - 2 AND a.ordinal + 2
ORDER BY n.ordinal;
