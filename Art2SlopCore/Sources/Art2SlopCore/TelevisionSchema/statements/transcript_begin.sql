-- Transcription, step 1: a new partial transcript for :media_id. An earlier
-- transcript, complete or not, is replaced, and its segments go with it.
-- :engine is speech_analyzer or sf_speech_recognizer.
DELETE FROM transcript WHERE media_id = :media_id;
INSERT INTO transcript (media_id, status, locale, engine, word_count, created_us)
VALUES (:media_id, 'partial', :locale, :engine, 0, :now_us);
