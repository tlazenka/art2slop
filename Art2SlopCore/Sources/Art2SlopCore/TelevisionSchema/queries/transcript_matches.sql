-- Where something is said: for each present, playable item with a complete
-- transcript, its best line matching :fts_query (from SearchQuery: quoted
-- prefix terms, all in the same line), when it is said, and how many lines
-- match. The best lines first, by bm25; the title is the one written from the
-- transcript where there is one.
WITH hits AS (
    SELECT media_id, ordinal, bm25(transcript_segment_search) AS score
    FROM transcript_segment_search
    WHERE transcript_segment_search MATCH :fts_query
),
ranked AS (
    SELECT media_id, ordinal, score,
           ROW_NUMBER() OVER (PARTITION BY media_id ORDER BY score, ordinal) AS best,
           COUNT(*) OVER (PARTITION BY media_id) AS matching_lines
    FROM hits
)
SELECT media.media_id,
       media.relative_path,
       COALESCE(written.text, media.title) AS title,
       media.series_name,
       media.season_number,
       media.episode_number,
       segment.start_ms,
       segment.end_ms,
       segment.text AS line,
       ranked.matching_lines,
       -- Resolve context by the unique (media_id, ordinal) key after ranking.
       -- Neighbors need not match the query and do not affect its score or count.
       (SELECT text FROM transcript_segment
        WHERE media_id = ranked.media_id AND ordinal = ranked.ordinal - 2) AS before_2,
       (SELECT text FROM transcript_segment
        WHERE media_id = ranked.media_id AND ordinal = ranked.ordinal - 1) AS before_1,
       (SELECT text FROM transcript_segment
        WHERE media_id = ranked.media_id AND ordinal = ranked.ordinal + 1) AS after_1,
       (SELECT text FROM transcript_segment
        WHERE media_id = ranked.media_id AND ordinal = ranked.ordinal + 2) AS after_2
FROM ranked
JOIN media_item AS media ON media.media_id = ranked.media_id
JOIN transcript ON transcript.media_id = media.media_id AND transcript.status = 'complete'
JOIN transcript_segment AS segment ON segment.media_id = ranked.media_id AND segment.ordinal = ranked.ordinal
LEFT JOIN media_summary AS written ON written.media_id = media.media_id AND written.kind = 'title'
WHERE ranked.best = 1
  AND media.availability = 'present'
  AND media.probe_status = 'playable'
ORDER BY ranked.score, media.relative_path
LIMIT :limit;
