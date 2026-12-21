-- Required catalog parameters that an event lacks. Empty when consistent.
SELECT event.event_bundle_sequence_id, event.event_name, declared.key AS missing_key
FROM ga_event AS event
JOIN ga_event_catalog_param AS declared
  ON declared.event_name = event.event_name AND declared.required = 1
LEFT JOIN ga_event_param AS param
  ON param.event_id = event.event_id AND param.key = declared.key
WHERE param.event_id IS NULL
ORDER BY event.event_bundle_sequence_id, declared.key;
