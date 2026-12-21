-- Creates an instance in its definition's initial state. Inserts nothing when
-- the kind is unknown or its concurrency scope is already claimed; the
-- caller reads queries/workflow_active.sql to report the holder.
INSERT INTO workflow_instance (
    instance_id, kind, subject_id, incarnation, state, revision, context_json, created_us, updated_us
)
SELECT :instance_id, definition.kind, :subject_id, :incarnation, definition.initial_state, 0,
       :context_json, :now_us, :now_us
FROM workflow_definition AS definition
WHERE definition.kind = :kind
  AND NOT EXISTS (
      SELECT 1
      FROM workflow_active_scope AS scope
      WHERE scope.kind = definition.kind
        AND scope.scope_key = CASE definition.concurrency WHEN 'single' THEN '*' ELSE :subject_id END
  );
