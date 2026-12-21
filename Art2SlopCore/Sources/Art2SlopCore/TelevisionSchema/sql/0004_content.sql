-- On-device transcripts, summaries and full-text search.
--
-- Transcripts come from the Speech framework with on-device recognition only;
-- summaries from Foundation Models' on-device SystemLanguageModel, or an
-- extractive fallback. Nothing here is fetched from the network. Segment
-- offsets use the same millisecond timeline that later annotations
-- (pop-up-video notes) will use.

CREATE TABLE transcript (
    media_id    TEXT PRIMARY KEY NOT NULL REFERENCES media_item (media_id) ON DELETE CASCADE,
    status      TEXT NOT NULL CHECK (status IN ('partial', 'complete')),
    locale      TEXT NOT NULL CHECK (length(locale) BETWEEN 2 AND 35),
    engine      TEXT NOT NULL CHECK (engine IN ('speech_analyzer', 'sf_speech_recognizer', 'fixture')),
    word_count  INTEGER NOT NULL CHECK (typeof(word_count) = 'integer' AND word_count >= 0),
    created_us  INTEGER NOT NULL CHECK (created_us >= 0)
);

-- segment_id is declared so that it is the rowid and VACUUM keeps it: the
-- segment index below shares it.
CREATE TABLE transcript_segment (
    segment_id INTEGER PRIMARY KEY,
    media_id   TEXT NOT NULL REFERENCES transcript (media_id) ON DELETE CASCADE,
    ordinal    INTEGER NOT NULL CHECK (typeof(ordinal) = 'integer' AND ordinal >= 0),
    start_ms   INTEGER NOT NULL CHECK (typeof(start_ms) = 'integer' AND start_ms >= 0),
    end_ms     INTEGER NOT NULL,
    text       TEXT NOT NULL CHECK (length(trim(text)) > 0),
    UNIQUE (media_id, ordinal),
    CHECK (end_ms >= start_ms)
);

-- Segments of a complete transcript are frozen; re-transcription replaces the
-- transcript row (cascading its segments).
CREATE TRIGGER transcript_segment_frozen
BEFORE INSERT ON transcript_segment
WHEN (SELECT status FROM transcript WHERE media_id = NEW.media_id) = 'complete'
BEGIN
    SELECT RAISE(ABORT, 'a complete transcript cannot gain segments');
END;

CREATE TABLE media_summary (
    media_id   TEXT NOT NULL REFERENCES media_item (media_id) ON DELETE CASCADE,
    kind       TEXT NOT NULL CHECK (kind IN ('title', 'abstract', 'fun_fact', 'mood')),
    model      TEXT NOT NULL CHECK (model IN ('foundation_models', 'extractive', 'fixture')),
    text       TEXT NOT NULL CHECK (length(trim(text)) BETWEEN 1 AND 2000),
    created_us INTEGER NOT NULL CHECK (created_us >= 0),
    PRIMARY KEY (media_id, kind)
);

-- Names, places and topics from NaturalLanguage tagging of the transcript.
CREATE TABLE media_keyword (
    media_id TEXT NOT NULL REFERENCES media_item (media_id) ON DELETE CASCADE,
    keyword  TEXT NOT NULL CHECK (length(trim(keyword)) BETWEEN 1 AND 60),
    kind     TEXT NOT NULL CHECK (kind IN ('person', 'place', 'organization', 'topic')),
    weight   REAL NOT NULL CHECK (weight > 0),
    PRIMARY KEY (media_id, keyword)
);

-- One searchable row per media item, maintained by the triggers below.
-- remove_diacritics 2 needs SQLite 3.27 (iOS 13).
CREATE VIRTUAL TABLE media_search USING fts5 (
    media_id UNINDEXED,
    title,
    series,
    summary,
    transcript,
    tokenize = 'unicode61 remove_diacritics 2'
);

CREATE TRIGGER media_search_insert_item
AFTER INSERT ON media_item
BEGIN
    INSERT INTO media_search (media_id, title, series, summary, transcript)
    VALUES (NEW.media_id, NEW.title, COALESCE(NEW.series_name, ''), '', '');
END;

-- A title written from the transcript stands in for the scan's title.
CREATE TRIGGER media_search_update_item
AFTER UPDATE OF title, series_name ON media_item
BEGIN
    UPDATE media_search
    SET title = COALESCE(
            (SELECT text FROM media_summary WHERE media_id = NEW.media_id AND kind = 'title'),
            NEW.title
        ),
        series = COALESCE(NEW.series_name, '')
    WHERE media_id = NEW.media_id;
END;

CREATE TRIGGER media_search_delete_item
AFTER DELETE ON media_item
BEGIN
    DELETE FROM media_search WHERE media_id = OLD.media_id;
END;

CREATE TRIGGER media_search_summary_insert
AFTER INSERT ON media_summary
WHEN NEW.kind = 'abstract'
BEGIN
    UPDATE media_search SET summary = NEW.text WHERE media_id = NEW.media_id;
END;

CREATE TRIGGER media_search_summary_update
AFTER UPDATE OF text ON media_summary
WHEN NEW.kind = 'abstract'
BEGIN
    UPDATE media_search SET summary = NEW.text WHERE media_id = NEW.media_id;
END;

CREATE TRIGGER media_search_title_insert
AFTER INSERT ON media_summary
WHEN NEW.kind = 'title'
BEGIN
    UPDATE media_search SET title = NEW.text WHERE media_id = NEW.media_id;
END;

CREATE TRIGGER media_search_title_update
AFTER UPDATE OF text ON media_summary
WHEN NEW.kind = 'title'
BEGIN
    UPDATE media_search SET title = NEW.text WHERE media_id = NEW.media_id;
END;

CREATE TRIGGER media_search_title_delete
AFTER DELETE ON media_summary
WHEN OLD.kind = 'title'
BEGIN
    UPDATE media_search
    SET title = COALESCE((SELECT title FROM media_item WHERE media_id = OLD.media_id), '')
    WHERE media_id = OLD.media_id;
END;

CREATE TRIGGER media_search_summary_delete
AFTER DELETE ON media_summary
WHEN OLD.kind = 'abstract'
BEGIN
    UPDATE media_search SET summary = '' WHERE media_id = OLD.media_id;
END;

CREATE TRIGGER media_search_transcript_complete
AFTER UPDATE OF status ON transcript
WHEN NEW.status = 'complete'
BEGIN
    UPDATE media_search
    SET transcript = COALESCE((
        SELECT group_concat(text, ' ')
        FROM (SELECT text FROM transcript_segment WHERE media_id = NEW.media_id ORDER BY ordinal)
    ), '')
    WHERE media_id = NEW.media_id;
END;

CREATE TRIGGER media_search_transcript_delete
AFTER DELETE ON transcript
BEGIN
    UPDATE media_search SET transcript = '' WHERE media_id = OLD.media_id;
END;

-- A file whose bytes changed has a stale transcript, summaries and keywords.
-- They go with the change, so the item is transcribed again once it is
-- probed. media_upsert changes the size and date only when the bytes changed.
CREATE TRIGGER media_content_stale
AFTER UPDATE OF file_size_bytes, content_modified_us ON media_item
WHEN OLD.file_size_bytes <> NEW.file_size_bytes
  OR OLD.content_modified_us <> NEW.content_modified_us
BEGIN
    DELETE FROM transcript WHERE media_id = NEW.media_id;
    DELETE FROM media_summary WHERE media_id = NEW.media_id;
    DELETE FROM media_keyword WHERE media_id = NEW.media_id;
END;

-- Each transcript segment on its own, so a match can name its line and when
-- it is said. A row's rowid is its segment_id. Partial transcripts are indexed
-- too, and readers keep to complete ones. Deleting a transcript cascades to
-- its segments, and the cascade fires transcript_segment_search_delete.
CREATE VIRTUAL TABLE transcript_segment_search USING fts5 (
    media_id UNINDEXED,
    ordinal UNINDEXED,
    text,
    tokenize = 'unicode61 remove_diacritics 2'
);

CREATE TRIGGER transcript_segment_search_insert
AFTER INSERT ON transcript_segment
BEGIN
    INSERT INTO transcript_segment_search (rowid, media_id, ordinal, text)
    VALUES (NEW.segment_id, NEW.media_id, NEW.ordinal, NEW.text);
END;

CREATE TRIGGER transcript_segment_search_delete
AFTER DELETE ON transcript_segment
BEGIN
    DELETE FROM transcript_segment_search WHERE rowid = OLD.segment_id;
END;

-- The words in that index, each with the lines that say it, for completing a
-- word typed in search. Words are as the index folds them: lowercase, without
-- accents.
CREATE VIRTUAL TABLE transcript_segment_terms USING fts5vocab (transcript_segment_search, 'row');
