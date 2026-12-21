-- Creates or replaces a saved playlist and its ordered items. :media_ids_json
-- is a JSON array of distinct media_id values in playlist order.
INSERT INTO playlist (playlist_id, kind, name, rules_json, created_us, updated_us)
VALUES (:playlist_id, 'saved', :name, :rules_json, :now_us, :now_us)
ON CONFLICT (playlist_id) DO UPDATE SET
    name = excluded.name,
    rules_json = excluded.rules_json,
    updated_us = excluded.updated_us
WHERE playlist.kind = 'saved';

DELETE FROM playlist_item
WHERE playlist_id = :playlist_id
  AND EXISTS (SELECT 1 FROM playlist WHERE playlist_id = :playlist_id AND kind = 'saved');

INSERT INTO playlist_item (playlist_id, position, media_id)
SELECT :playlist_id, CAST(item.key AS INTEGER), item.value
FROM json_each(:media_ids_json) AS item
WHERE EXISTS (SELECT 1 FROM playlist WHERE playlist_id = :playlist_id AND kind = 'saved');
