SELECT instance_id, revision, source, event, destination, context_json, occurred_us
FROM workflow_receipt
WHERE command_id = :command_id;
