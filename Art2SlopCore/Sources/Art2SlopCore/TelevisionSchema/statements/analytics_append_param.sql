-- Exactly one of :string_value, :int_value, :double_value is non-null.
INSERT INTO ga_event_param (event_id, key, string_value, int_value, float_value, double_value)
VALUES (:event_id, :key, :string_value, :int_value, NULL, :double_value);
