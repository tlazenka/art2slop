-- A rule counts local actions, including follows that were later undone.
-- Read the same thresholds for eligibility and the explanation on screen.
WITH rule(id, priority, min_launches, action, min_actions, action_label, count_label, title, message, note) AS (
    VALUES ('account_username', 1, 2, 'follow_show', 2, 'show follows', 'show follows',
            'Choose a username',
            'Give your account a name you’ll recognize in Settings.',
            'Server sync is optional. You can keep using the app offline.'),
           ('bluetooth_button', 2, 2, 'play_pause', 3, 'taps on Play/Pause', 'taps',
            'Connect a Bluetooth button',
            'Use a physical button to play or pause without reaching for the screen.',
            'This demo uses a simulated Flic button. No Bluetooth hardware is needed.')
),
activity AS (
    SELECT event, COUNT(*) AS total
    FROM analytics
    WHERE event IN (SELECT action FROM rule UNION ALL SELECT 'app_launch')
      AND occurred_at >= :start AND occurred_at < :end
    GROUP BY event
)
SELECT rule.id, title, message, note,
       printf('This tip appears after %d app launches and %d %s.',
              min_launches, min_actions, action_label) AS reason,
       printf('On this device · %d launches · %d %s', launches.total, actions.total, count_label) AS activity
FROM rule
JOIN activity AS launches ON launches.event = 'app_launch'
JOIN activity AS actions ON actions.event = rule.action
WHERE launches.total >= min_launches AND actions.total >= min_actions
  AND NOT EXISTS (
      SELECT 1 FROM analytics
      WHERE event = 'feature_prompt_shown'
        AND occurred_at >= :start AND occurred_at < :end
        AND json_extract(properties, '$.prompt_id') = rule.id
  )
ORDER BY priority, rule.id
LIMIT :limit;
