-- Likely next listener actions after :from_event. When this local hour has
-- at least three observed transitions, it is weighted 0.7 against the
-- all-hours distribution; otherwise the all-hours distribution is used.
-- Probabilities over all returned candidates sum to 1 before LIMIT.
WITH hour_counts AS (
    SELECT to_event, occurrences
    FROM ga_action_transition
    WHERE from_event = :from_event AND local_hour = :local_hour
),
all_counts AS (
    SELECT to_event, SUM(occurrences) AS occurrences
    FROM ga_action_transition
    WHERE from_event = :from_event
    GROUP BY to_event
),
totals AS (
    SELECT (SELECT COALESCE(SUM(occurrences), 0) FROM hour_counts) AS hour_total,
           (SELECT COALESCE(SUM(occurrences), 0) FROM all_counts) AS all_total
)
SELECT all_counts.to_event,
       all_counts.occurrences,
       COALESCE(hour_counts.occurrences, 0) AS occurrences_this_hour,
       ROUND(
           CASE
               WHEN totals.hour_total >= 3
               THEN 0.7 * COALESCE(hour_counts.occurrences, 0) / totals.hour_total
                  + 0.3 * all_counts.occurrences / totals.all_total
               ELSE 1.0 * all_counts.occurrences / totals.all_total
           END,
           4
       ) AS probability
FROM all_counts
CROSS JOIN totals
LEFT JOIN hour_counts ON hour_counts.to_event = all_counts.to_event
ORDER BY probability DESC, all_counts.to_event
LIMIT :limit;
