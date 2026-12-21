-- How far transcription has got across the present, playable library, one
-- row per stage: transcribed (a complete transcript), skipped (no audio, no
-- speech or an unsupported language), failed (waiting to retry) and waiting
-- (everything else, including items never queued and work in progress).
WITH latest AS (
    SELECT subject_id, state,
           ROW_NUMBER() OVER (
               PARTITION BY subject_id ORDER BY created_us DESC, instance_id DESC
           ) AS recency
    FROM workflow_instance
    WHERE kind = 'transcription'
),
stages AS (
    SELECT CASE
               WHEN EXISTS (
                   SELECT 1 FROM transcript
                   WHERE transcript.media_id = media.media_id AND transcript.status = 'complete'
               ) THEN 'transcribed'
               WHEN media.has_audio = 0 OR latest.state = 'skipped' THEN 'skipped'
               WHEN latest.state = 'failed' THEN 'failed'
               ELSE 'waiting'
           END AS stage
    FROM media_item AS media
    LEFT JOIN latest ON latest.subject_id = media.media_id AND latest.recency = 1
    WHERE media.availability = 'present' AND media.probe_status = 'playable'
)
SELECT stage, COUNT(*) AS items
FROM stages
GROUP BY stage
ORDER BY CASE stage WHEN 'transcribed' THEN 0 WHEN 'waiting' THEN 1 WHEN 'failed' THEN 2 ELSE 3 END;
