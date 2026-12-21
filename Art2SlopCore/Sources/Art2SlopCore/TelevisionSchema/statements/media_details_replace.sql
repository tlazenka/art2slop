-- Details, step 2: everything written from :media_id's transcript, replacing
-- what was there. :summaries_json is an array of {"kind", "text"} (kinds
-- title, abstract, fun_fact, mood; each at most once); :keywords_json an
-- array of {"keyword", "kind", "weight"}. :model is foundation_models or
-- extractive. The search triggers follow the title and abstract.
DELETE FROM media_summary WHERE media_id = :media_id;
INSERT INTO media_summary (media_id, kind, model, text, created_us)
SELECT :media_id, json_extract(value, '$.kind'), :model, json_extract(value, '$.text'), :now_us
FROM json_each(:summaries_json);
DELETE FROM media_keyword WHERE media_id = :media_id;
INSERT INTO media_keyword (media_id, keyword, kind, weight)
SELECT :media_id, json_extract(value, '$.keyword'), json_extract(value, '$.kind'), json_extract(value, '$.weight')
FROM json_each(:keywords_json);
