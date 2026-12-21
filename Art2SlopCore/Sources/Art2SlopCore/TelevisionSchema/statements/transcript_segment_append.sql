-- Transcription, step 2: one timed segment of a partial transcript, in
-- order. A complete transcript refuses new segments (transcript_segment_frozen).
INSERT INTO transcript_segment (media_id, ordinal, start_ms, end_ms, text)
VALUES (:media_id, :ordinal, :start_ms, :end_ms, :text);
