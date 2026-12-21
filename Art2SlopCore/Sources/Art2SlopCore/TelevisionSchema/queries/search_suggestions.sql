-- Suggestions for nonempty input. :fts_query is an FTS5 expression the caller
-- builds from quoted tokens with a prefix star (see SearchQuery), never raw
-- input. :like_prefix is the lowercased input with %, _ and \ escaped by \
-- and a trailing %. At most three history rows come first, then library
-- matches ranked by bm25 with column weights title 10, series 6, summary 2,
-- transcript 1. bm25 is not rounded: for a term found in most rows its IDF is
-- clamped near zero, and only the unrounded scores keep the column order.
WITH history AS (
    SELECT search_term,
           COUNT(*) AS uses,
           MAX(event_timestamp) AS last_us
    FROM v_search_event
    WHERE lower(search_term) LIKE :like_prefix ESCAPE '\'
      AND event_timestamp >= :now_us - 7776000000000
    GROUP BY search_term
),
history_scored AS (
    SELECT 'history' AS kind,
           NULL AS media_id,
           search_term AS text,
           'Searched before' AS detail,
           MIN(uses, 20) * 2
             + CASE
                   WHEN :now_us - last_us <= 86400000000 THEN 12
                   WHEN :now_us - last_us <= 604800000000 THEN 8
                   WHEN :now_us - last_us <= 2592000000000 THEN 4
                   ELSE 0
               END AS relevance
    FROM history
    ORDER BY relevance DESC, text
    LIMIT 3
),
media_matches AS (
    SELECT 'media' AS kind,
           media.media_id,
           media.title AS text,
           COALESCE(media.series_name, '') AS detail,
           -bm25(media_search, 0.0, 10.0, 6.0, 2.0, 1.0) AS relevance
    FROM media_search
    JOIN media_item AS media ON media.media_id = media_search.media_id
    WHERE media_search MATCH :fts_query
      AND media.availability = 'present'
)
SELECT kind, media_id, text, detail, relevance
FROM (
    SELECT kind, media_id, text, detail, relevance, 0 AS kind_rank FROM history_scored
    UNION ALL
    SELECT kind, media_id, text, detail, relevance, 1 AS kind_rank FROM media_matches
)
ORDER BY kind_rank, relevance DESC, text, media_id
LIMIT :limit;
