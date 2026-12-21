-- The most recent listener action, for next-action prediction.
SELECT event.event_name,
       event.event_timestamp
FROM ga_event AS event
JOIN ga_event_catalog AS catalog
  ON catalog.event_name = event.event_name AND catalog.is_action = 1
ORDER BY event.event_bundle_sequence_id DESC
LIMIT 1;
