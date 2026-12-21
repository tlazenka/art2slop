SELECT playlist_id, kind, name, rules_json, created_us, updated_us
FROM playlist
WHERE playlist_id = :playlist_id;
