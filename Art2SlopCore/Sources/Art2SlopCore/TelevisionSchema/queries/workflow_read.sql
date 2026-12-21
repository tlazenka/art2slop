SELECT instance_id, kind, subject_id, incarnation, state, revision, context_json, created_us, updated_us
FROM workflow_instance
WHERE instance_id = :instance_id;
