-- The present library, series grouped and in episode order.
SELECT media.media_id,
       media.relative_path,
       media.title,
       media.series_name,
       media.season_number,
       media.episode_number,
       media.duration_ms,
       media.probe_status,
       COALESCE(progress.position_ms, 0) AS position_ms,
       COALESCE(stats.starts, 0) AS starts,
       COALESCE(stats.completions, 0) AS completions,
       stats.last_start_us,
       EXISTS (
           SELECT 1 FROM transcript
           WHERE transcript.media_id = media.media_id AND transcript.status = 'complete'
       ) AS has_transcript,
       (SELECT text FROM media_summary
        WHERE media_summary.media_id = media.media_id AND media_summary.kind = 'abstract') AS summary
FROM media_item AS media
LEFT JOIN media_progress AS progress ON progress.media_id = media.media_id
LEFT JOIN v_media_play_stats AS stats ON stats.media_id = media.media_id
WHERE media.availability = 'present'
ORDER BY COALESCE(media.series_name, media.title),
         media.season_number,
         media.episode_number,
         media.title,
         media.media_id;
