SELECT event_name
FROM workflow_transition_event
WHERE kind = :kind AND source = :source AND event = :event
ORDER BY ordinal;
