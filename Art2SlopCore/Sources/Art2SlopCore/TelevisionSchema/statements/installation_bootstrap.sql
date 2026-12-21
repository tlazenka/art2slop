-- Idempotent: the first open creates the offline account and installation.
INSERT INTO account (account_id, kind, created_us)
SELECT :account_id, 'offline', :now_us
WHERE NOT EXISTS (SELECT 1 FROM installation);

INSERT INTO installation (singleton, installation_id, account_id, first_open_us)
SELECT 1, :installation_id, :account_id, :now_us
WHERE NOT EXISTS (SELECT 1 FROM installation);
