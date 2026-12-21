-- What to transcribe next, in the order the files arrived, then by path: present, playable
-- items not known to lack audio, without a complete transcript, whose latest
-- transcription was not skipped. instance_id and state are that latest
-- transcription workflow, or null when there has been none.
WITH latest AS (
    SELECT subject_id, instance_id, state,
           ROW_NUMBER() OVER (
               PARTITION BY subject_id ORDER BY created_us DESC, instance_id DESC
           ) AS recency
    FROM workflow_instance
    WHERE kind = 'transcription'
)
SELECT media.media_id,
       media.relative_path,
       media.title,
       media.duration_ms,
       latest.instance_id,
       latest.state
FROM media_item AS media
LEFT JOIN latest ON latest.subject_id = media.media_id AND latest.recency = 1
WHERE media.availability = 'present'
  AND media.probe_status = 'playable'
  AND COALESCE(media.has_audio, 1) = 1
  AND COALESCE(latest.state, '') <> 'skipped'
  AND NOT EXISTS (
      SELECT 1 FROM transcript
      WHERE transcript.media_id = media.media_id AND transcript.status = 'complete'
  )
ORDER BY media.added_us, media.relative_path
LIMIT :limit;
