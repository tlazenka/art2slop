-- Suggestions for an empty search field: frequent and recent searches.
SELECT search_term AS text,
       COUNT(*) AS uses,
       MAX(event_timestamp) AS last_used_us
FROM v_search_event
WHERE event_timestamp >= :now_us - 7776000000000
GROUP BY search_term
ORDER BY MIN(COUNT(*), 20) * 2
           + CASE
                 WHEN :now_us - MAX(event_timestamp) <= 86400000000 THEN 12
                 WHEN :now_us - MAX(event_timestamp) <= 604800000000 THEN 8
                 WHEN :now_us - MAX(event_timestamp) <= 2592000000000 THEN 4
                 ELSE 0
             END DESC,
         last_used_us DESC,
         text
LIMIT :limit;
