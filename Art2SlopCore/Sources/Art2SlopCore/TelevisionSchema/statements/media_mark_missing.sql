-- Library scan, step 1: anything present before but absent from this scan.
-- :present_paths_json is a JSON array of the relative paths found.
UPDATE media_item
SET availability = 'missing'
WHERE availability = 'present'
  AND relative_path NOT IN (SELECT value FROM json_each(:present_paths_json));
