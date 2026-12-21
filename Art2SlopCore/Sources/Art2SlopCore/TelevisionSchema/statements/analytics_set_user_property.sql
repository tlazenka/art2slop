INSERT INTO ga_user_property (key, string_value, int_value, double_value, set_timestamp_micros)
VALUES (:key, :string_value, :int_value, :double_value, :set_timestamp_micros)
ON CONFLICT (key) DO UPDATE SET
    string_value = excluded.string_value,
    int_value = excluded.int_value,
    double_value = excluded.double_value,
    set_timestamp_micros = excluded.set_timestamp_micros;
