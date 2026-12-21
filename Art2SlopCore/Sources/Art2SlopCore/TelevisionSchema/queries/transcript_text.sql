-- A complete transcript's segments, in order, to write details from.
SELECT segment.ordinal, segment.start_ms, segment.end_ms, segment.text
FROM transcript_segment AS segment
JOIN transcript ON transcript.media_id = segment.media_id AND transcript.status = 'complete'
WHERE segment.media_id = :media_id
ORDER BY segment.ordinal;
