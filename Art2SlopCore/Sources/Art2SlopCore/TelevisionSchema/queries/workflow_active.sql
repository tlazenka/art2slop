-- The instance holding :kind's concurrency scope for :subject_id, if any.
SELECT instance.instance_id, instance.kind, instance.subject_id, instance.incarnation, instance.state,
       instance.revision, instance.context_json, instance.created_us, instance.updated_us
FROM workflow_definition AS definition
JOIN workflow_active_scope AS scope
  ON scope.kind = definition.kind
 AND scope.scope_key = CASE definition.concurrency WHEN 'single' THEN '*' ELSE :subject_id END
JOIN workflow_instance AS instance ON instance.instance_id = scope.instance_id
WHERE definition.kind = :kind;
