SELECT installation_id,
       account_id,
       first_open_us,
       EXISTS (SELECT 1 FROM ga_event WHERE event_name = 'first_open') AS has_first_open
FROM installation
WHERE singleton = 1;
