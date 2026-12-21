-- Library scan, step 3 (per file). A new path inserts a pending item. A known
-- path is marked present; changed bytes reset its probe. A second file with
-- an episode identity that another present file already holds is kept as a
-- plain video rather than rejected.
INSERT INTO media_item (
    media_id, relative_path, title, series_name, season_number, episode_number, episode_key,
    probe_status, duration_ms, has_video, has_audio, file_size_bytes, content_modified_us,
    availability, added_us, last_seen_us
)
SELECT :media_id, :relative_path, :title,
       CASE WHEN duplicate.media_id IS NULL THEN :series_name END,
       CASE WHEN duplicate.media_id IS NULL THEN :season_number END,
       CASE WHEN duplicate.media_id IS NULL THEN :episode_number END,
       CASE WHEN duplicate.media_id IS NULL THEN :episode_key END,
       'pending', NULL, NULL, NULL, :file_size_bytes, :content_modified_us,
       'present', :now_us, :now_us
FROM (SELECT 1) AS input
LEFT JOIN media_item AS duplicate
  ON duplicate.episode_key = :episode_key
 AND duplicate.relative_path <> :relative_path
WHERE true
ON CONFLICT (relative_path) DO UPDATE SET
    availability = 'present',
    last_seen_us = excluded.last_seen_us,
    probe_status = CASE
        WHEN media_item.file_size_bytes <> excluded.file_size_bytes
          OR media_item.content_modified_us <> excluded.content_modified_us
        THEN 'pending' ELSE media_item.probe_status END,
    duration_ms = CASE
        WHEN media_item.file_size_bytes <> excluded.file_size_bytes
          OR media_item.content_modified_us <> excluded.content_modified_us
        THEN NULL ELSE media_item.duration_ms END,
    has_video = CASE
        WHEN media_item.file_size_bytes <> excluded.file_size_bytes
          OR media_item.content_modified_us <> excluded.content_modified_us
        THEN NULL ELSE media_item.has_video END,
    has_audio = CASE
        WHEN media_item.file_size_bytes <> excluded.file_size_bytes
          OR media_item.content_modified_us <> excluded.content_modified_us
        THEN NULL ELSE media_item.has_audio END,
    file_size_bytes = excluded.file_size_bytes,
    content_modified_us = excluded.content_modified_us;
