-- Replaces the single selection queue: "select videos, then play them".
-- :playlist_id is used only when no queue exists yet.
INSERT INTO playlist (playlist_id, kind, name, rules_json, created_us, updated_us)
SELECT :playlist_id, 'queue', :name, :rules_json, :now_us, :now_us
WHERE NOT EXISTS (SELECT 1 FROM playlist WHERE kind = 'queue');

UPDATE playlist
SET name = :name, rules_json = :rules_json, updated_us = :now_us
WHERE kind = 'queue' AND updated_us <= :now_us;

DELETE FROM playlist_item
WHERE playlist_id = (SELECT playlist_id FROM playlist WHERE kind = 'queue');

INSERT INTO playlist_item (playlist_id, position, media_id)
SELECT (SELECT playlist_id FROM playlist WHERE kind = 'queue'), CAST(item.key AS INTEGER), item.value
FROM json_each(:media_ids_json) AS item
WHERE true;
