INSERT INTO sleep_sample (sample_id, start_us, end_us, stage, source_name, imported_us)
VALUES (:sample_id, :start_us, :end_us, :stage, :source_name, :now_us)
ON CONFLICT (sample_id) DO UPDATE SET
    start_us = excluded.start_us,
    end_us = excluded.end_us,
    stage = excluded.stage,
    source_name = excluded.source_name,
    imported_us = excluded.imported_us;
