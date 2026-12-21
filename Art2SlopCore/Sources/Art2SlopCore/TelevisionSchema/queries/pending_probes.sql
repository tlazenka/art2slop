SELECT media_id, relative_path
FROM media_item
WHERE probe_status = 'pending' AND availability = 'present'
ORDER BY added_us, media_id;
