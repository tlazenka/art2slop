-- AVAsset's answer for a pending item. :probe_status is playable or unsupported.
UPDATE media_item
SET probe_status = :probe_status,
    duration_ms = :duration_ms,
    has_video = :has_video,
    has_audio = :has_audio
WHERE media_id = :media_id AND probe_status = 'pending';
