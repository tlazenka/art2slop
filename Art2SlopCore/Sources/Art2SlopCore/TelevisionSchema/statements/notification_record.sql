-- Inserts nothing when the candidate was already scheduled once.
INSERT INTO notification_log (notification_id, category, candidate_key, scheduled_for_us, created_us)
VALUES (:notification_id, :category, :candidate_key, :scheduled_for_us, :now_us)
ON CONFLICT (candidate_key) DO NOTHING;
