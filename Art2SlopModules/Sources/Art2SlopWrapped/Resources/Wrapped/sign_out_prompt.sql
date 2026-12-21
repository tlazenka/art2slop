-- Check the last event in insertion order, even if the device clock changed.
-- Match every new tap, including a retry after cancelling the sheet.
WITH latest AS (
    SELECT event, occurred_at, properties
    FROM analytics
    WHERE occurred_at >= :start AND occurred_at < :end
    ORDER BY id DESC
    LIMIT 1
)
SELECT 'sign_out' AS id,
       'Sign out on this device?' AS title,
       'Signing out removes your local profile, follows, playback history and searches. This cannot be undone.' AS message,
       NULL AS note,
       'You tapped Sign out in Settings.' AS reason,
       strftime('On this device · %Y-%m-%d %H:%M',
                occurred_at + coalesce(json_extract(properties, '$.utc_offset'), :fallback_offset),
                'unixepoch') AS activity
FROM latest
WHERE event = 'sign_out_requested';
