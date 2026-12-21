SELECT search_term, COUNT(*) AS uses, MAX(event_timestamp) AS last_used_us
FROM v_search_event
WHERE event_timestamp >= :start_us AND event_timestamp < :end_us
GROUP BY search_term
ORDER BY uses DESC, last_used_us DESC, search_term
LIMIT :limit;
