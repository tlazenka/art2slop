INSERT INTO ga_event_user_property (event_id, key, string_value, int_value, double_value, set_timestamp_micros)
SELECT :event_id, key, string_value, int_value, double_value, set_timestamp_micros
FROM ga_user_property
WHERE true;
