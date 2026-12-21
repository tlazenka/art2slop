INSERT INTO media_progress (media_id, position_ms, updated_us)
VALUES (:media_id, :position_ms, :now_us)
ON CONFLICT (media_id) DO UPDATE SET
    position_ms = excluded.position_ms,
    updated_us = excluded.updated_us;
