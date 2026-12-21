-- Library scan, step 2 (per file): a missing episode reappeared under a new
-- name. Move the existing row, keeping its identity, progress and history.
UPDATE media_item
SET relative_path = :relative_path,
    availability = 'present',
    file_size_bytes = :file_size_bytes,
    content_modified_us = :content_modified_us,
    probe_status = 'pending',
    duration_ms = NULL,
    has_video = NULL,
    has_audio = NULL,
    last_seen_us = :now_us
WHERE episode_key = :episode_key
  AND availability = 'missing'
  AND relative_path <> :relative_path
  AND NOT EXISTS (SELECT 1 FROM media_item WHERE relative_path = :relative_path);
