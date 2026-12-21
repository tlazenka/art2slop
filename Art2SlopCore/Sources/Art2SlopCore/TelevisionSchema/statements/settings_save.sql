INSERT INTO settings_document (schema_id, body_json, updated_us)
VALUES (:schema_id, :body_json, :now_us)
ON CONFLICT (schema_id) DO UPDATE SET
    body_json = excluded.body_json,
    updated_us = excluded.updated_us;
