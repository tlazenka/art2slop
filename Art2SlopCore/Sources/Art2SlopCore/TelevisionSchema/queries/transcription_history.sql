-- One file's transcription workflows, oldest first: each transition, for
-- diagnostics and tests.
SELECT receipt.instance_id, receipt.revision, receipt.source, receipt.event, receipt.destination, receipt.occurred_us
FROM workflow_receipt AS receipt
JOIN workflow_instance AS instance ON instance.instance_id = receipt.instance_id
WHERE instance.kind = 'transcription' AND instance.subject_id = :media_id
ORDER BY instance.created_us, instance.instance_id, receipt.revision;
