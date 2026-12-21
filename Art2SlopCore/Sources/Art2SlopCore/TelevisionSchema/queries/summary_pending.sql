-- Details, step 1: what to write details for, in the order transcripts were
-- made: present items with a complete transcript whose latest transcription
-- workflow has not finished. Usually it is summarizing; one left failed, or
-- interrupted between saving a transcript and recording it, is moved back
-- with the transcript's locale, engine and word count.
WITH latest AS (
    SELECT subject_id, instance_id, state,
           ROW_NUMBER() OVER (
               PARTITION BY subject_id ORDER BY created_us DESC, instance_id DESC
           ) AS recency
    FROM workflow_instance
    WHERE kind = 'transcription'
)
SELECT media.media_id,
       media.title,
       media.series_name,
       transcript.locale,
       transcript.engine,
       transcript.word_count,
       latest.instance_id,
       latest.state
FROM media_item AS media
JOIN transcript ON transcript.media_id = media.media_id AND transcript.status = 'complete'
LEFT JOIN latest ON latest.subject_id = media.media_id AND latest.recency = 1
WHERE media.availability = 'present'
  AND COALESCE(latest.state, 'queued') NOT IN ('complete', 'skipped')
ORDER BY transcript.created_us, media.relative_path
LIMIT :limit;
