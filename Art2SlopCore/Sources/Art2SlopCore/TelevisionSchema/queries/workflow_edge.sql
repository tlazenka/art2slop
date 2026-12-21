-- The destination of :event from :source, when the definition declares it.
SELECT destination
FROM workflow_transition
WHERE kind = :kind AND source = :source AND event = :event;
