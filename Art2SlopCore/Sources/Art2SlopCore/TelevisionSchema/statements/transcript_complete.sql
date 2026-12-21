-- Transcription, step 3: freezes the transcript with its word count. The
-- media_search_transcript_complete trigger copies its text into search.
UPDATE transcript
SET status = 'complete', word_count = :word_count
WHERE media_id = :media_id AND status = 'partial';
