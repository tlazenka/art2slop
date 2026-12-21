-- Words said in the library that begin with :prefix, to complete a word
-- typed in search. :prefix must be folded as the index folds its words
-- (lowercase, without accents; see SearchQuery.wordPrefix). A word counts
-- only where a present, playable file with a complete transcript says it;
-- the words said in the most lines come first, and the word typed in full is
-- left out.
WITH candidate AS (
    SELECT term, doc AS lines
    FROM transcript_segment_terms
    WHERE term >= :prefix AND term < (:prefix || char(1114111))
      AND term <> :prefix
    ORDER BY doc DESC, term
    LIMIT 25
)
SELECT term AS word, lines
FROM candidate
WHERE EXISTS (
    SELECT 1
    FROM transcript_segment_search
    JOIN transcript_segment AS segment ON segment.segment_id = transcript_segment_search.rowid
    JOIN transcript ON transcript.media_id = segment.media_id AND transcript.status = 'complete'
    JOIN media_item AS media ON media.media_id = segment.media_id
    WHERE transcript_segment_search MATCH ('"' || candidate.term || '"')
      AND media.availability = 'present'
      AND media.probe_status = 'playable'
)
ORDER BY lines DESC, word
LIMIT :limit;
