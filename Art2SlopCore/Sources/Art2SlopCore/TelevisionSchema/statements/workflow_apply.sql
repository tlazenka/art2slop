-- Compare-and-swap transition. Inserts the receipt, and through its trigger
-- advances the instance, only when (instance, incarnation, revision, state)
-- is still the caller's witness and :event is declared from that state.
-- Zero rows means not applied. :context_json NULL keeps the current context.
INSERT INTO workflow_receipt (
    instance_id, revision, source, event, destination, context_json, command_id, occurred_us
)
SELECT instance.instance_id,
       instance.revision + 1,
       instance.state,
       edge.event,
       edge.destination,
       COALESCE(:context_json, instance.context_json),
       :command_id,
       :occurred_us
FROM workflow_instance AS instance
JOIN workflow_transition AS edge
  ON edge.kind = instance.kind
 AND edge.source = instance.state
 AND edge.event = :event
WHERE instance.instance_id = :instance_id
  AND instance.incarnation = :incarnation
  AND instance.revision = :expected_revision
  AND instance.state = :expected_state;
