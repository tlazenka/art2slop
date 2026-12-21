-- Append one GA4 event row. Sequence, date and the previous timestamp of the
-- same event name are derived here; identity comes from the installation row.
-- :event_timestamp must be the clamped value from queries/analytics_prepare.sql.
INSERT INTO ga_event (
    event_id, event_bundle_sequence_id, event_date, event_timestamp, event_previous_timestamp,
    event_name, user_id, user_pseudo_id, user_first_touch_timestamp, stream_id, platform,
    app_info_id, app_info_version, device_category, device_operating_system,
    device_operating_system_version, device_language, device_time_zone_offset_seconds
)
SELECT :event_id,
       COALESCE((SELECT MAX(event_bundle_sequence_id) FROM ga_event), 0) + 1,
       strftime('%Y%m%d', :event_timestamp / 1000000 + :device_time_zone_offset_seconds, 'unixepoch'),
       :event_timestamp,
       (SELECT MAX(event_timestamp) FROM ga_event WHERE event_name = :event_name),
       :event_name,
       :user_id,
       installation.installation_id,
       installation.first_open_us,
       :stream_id,
       :platform,
       :app_info_id,
       :app_info_version,
       :device_category,
       :device_operating_system,
       :device_operating_system_version,
       :device_language,
       :device_time_zone_offset_seconds
FROM installation
WHERE installation.singleton = 1;
