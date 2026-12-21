SELECT media_id, title, added_us, last_seen_us, probe_status, availability
FROM media_item
WHERE relative_path = :relative_path;
