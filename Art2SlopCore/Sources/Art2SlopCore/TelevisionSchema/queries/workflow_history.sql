SELECT revision, source, event, destination, context_json, command_id, occurred_us
FROM workflow_receipt
WHERE instance_id = :instance_id
ORDER BY revision;
