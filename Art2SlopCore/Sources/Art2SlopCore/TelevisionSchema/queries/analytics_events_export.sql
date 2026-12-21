-- BigQuery-export-like rows: one per event, event_params as a JSON array of
-- {key, value: {string_value, int_value, float_value, double_value}}.
SELECT event.event_date,
       event.event_timestamp,
       event.event_name,
       (SELECT json_group_array(json_object(
                   'key', param.key,
                   'value', json_object(
                       'string_value', param.string_value,
                       'int_value', param.int_value,
                       'float_value', param.float_value,
                       'double_value', param.double_value)))
        FROM (SELECT * FROM ga_event_param WHERE event_id = event.event_id ORDER BY key) AS param) AS event_params,
       event.event_previous_timestamp,
       event.event_bundle_sequence_id,
       event.user_id,
       event.user_pseudo_id,
       event.user_first_touch_timestamp,
       event.stream_id,
       event.platform,
       event.app_info_id,
       event.app_info_version,
       event.device_category,
       event.device_operating_system,
       event.device_operating_system_version,
       event.device_language,
       event.device_time_zone_offset_seconds
FROM ga_event AS event
WHERE event.event_timestamp >= :start_us AND event.event_timestamp < :end_us
ORDER BY event.event_bundle_sequence_id;
