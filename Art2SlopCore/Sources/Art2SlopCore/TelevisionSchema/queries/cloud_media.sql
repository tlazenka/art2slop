-- Local manifest for one file or the whole library. The relative path and
-- probe fields locate and verify bytes on this installation only.
SELECT media.media_id, media.relative_path, media.title, media.series_name,
       media.season_number, media.episode_number,
       media.file_size_bytes, media.content_modified_us,
       transcript.locale, transcript.engine, transcript.created_us AS transcript_created_us
FROM media_item AS media
LEFT JOIN transcript
  ON transcript.media_id = media.media_id AND transcript.status = 'complete'
WHERE media.availability = 'present'
  AND media.probe_status = 'playable'
  AND (:media_id IS NULL OR media.media_id = :media_id)
ORDER BY media.media_id;
