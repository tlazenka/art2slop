-- Apply once as the schema owner. Historical addresses remain private to
-- their original profile and audit records. Never derive a username from one.
BEGIN;
SET LOCAL search_path = pg_catalog, tv_private, pg_temp;

-- A username labels a profile within its authenticated account. Two
-- unrelated accounts can choose the same name without gaining access.
CREATE DOMAIN tv_private.profile_username AS text
    CHECK (VALUE COLLATE "C" ~ '^[A-Za-z0-9][A-Za-z0-9._-]{0,31}$');
ALTER TABLE tv_private.profiles RENAME COLUMN email TO legacy_email;
ALTER TABLE tv_private.profiles ADD COLUMN username profile_username;

CREATE OR REPLACE FUNCTION tv_private.snapshot(p profiles) RETURNS jsonb
LANGUAGE sql IMMUTABLE AS $$
    SELECT jsonb_strip_nulls(jsonb_build_object(
        'localUserID', p.local_id, 'revision', p.revision, 'username', p.username, 'follows', p.follows
    ))
$$;

CREATE OR REPLACE FUNCTION tv_private.sync_profile(account uuid, device uuid, input jsonb)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
    current_profile profiles;
    proposed profiles;
    client_id uuid := (input->>'localUserID')::uuid;
    client_username profile_username := input->>'username';
    client_follows text[];
    submission jsonb;
    expected bigint := (input->>'expectedRevision')::bigint;
    choice text := coalesce(input->>'resolution', 'sync');
    stale boolean;
BEGIN
    IF client_id IS NULL OR choice NOT IN ('sync','merge','duplicate')
       OR input ? 'email'
       OR jsonb_typeof(input->'username') NOT IN ('string','null')
       OR jsonb_typeof(input->'follows') IS DISTINCT FROM 'array'
       OR jsonb_array_length(input->'follows') > 10000
       OR EXISTS (SELECT FROM jsonb_array_elements(input->'follows') f
                  WHERE jsonb_typeof(f) <> 'string' OR length(btrim(f #>> '{}')) NOT BETWEEN 1 AND 512)
    THEN RAISE invalid_parameter_value; END IF;

    client_follows := ARRAY(SELECT DISTINCT btrim(name)
        FROM jsonb_array_elements_text(input->'follows') name ORDER BY 1);
    submission := jsonb_strip_nulls(jsonb_build_object('localUserID',client_id, 'username',client_username,
        'follows',client_follows, 'expectedRevision',expected));

    -- The caller has locked this installation. Lock the selected profile too,
    -- since another installation can edit it at the same time.
    SELECT p.* INTO STRICT current_profile
    FROM installations i JOIN profiles p USING (user_id, local_id)
    WHERE i.user_id = account AND i.installation_id = device FOR UPDATE OF p;

    -- A lost response must not create a second fork, or ask the user to
    -- approve the same merge again. Never replay over later edits.
    IF choice <> 'sync' AND EXISTS (
        SELECT FROM profile_history h
        WHERE h.user_id = account AND h.installation_id = device AND h.decision = choice
          AND h.submitted = submission AND h.result = snapshot(current_profile)
    ) THEN
        RETURN jsonb_build_object('profile', snapshot(current_profile), 'conflict', false);
    END IF;

    IF current_profile.revision > 0 AND choice = 'sync'
       AND client_id = current_profile.local_id
       AND (client_username IS NULL OR client_username = current_profile.username)
       AND client_follows = current_profile.follows THEN
        RETURN jsonb_build_object('profile', snapshot(current_profile), 'conflict', false);
    END IF;

    stale := expected IS DISTINCT FROM current_profile.revision
             AND NOT (expected IS NULL AND current_profile.revision = 0 AND choice = 'sync');
    proposed := current_profile;
    -- A stale confirmation is only a preview. The client has to present the
    -- new proposal again. Deliberate unfollows succeed on matching revisions.
    IF stale OR choice = 'merge' OR (choice = 'sync' AND client_id <> current_profile.local_id) THEN
        proposed.username := coalesce(current_profile.username, client_username);
        proposed.follows := ARRAY(SELECT DISTINCT name
            FROM unnest(current_profile.follows || client_follows) name ORDER BY 1);
        IF stale OR choice = 'sync' THEN
            RETURN jsonb_build_object('profile', snapshot(proposed), 'conflict', true);
        END IF;
    ELSE
        -- An older client can still sync follows without knowing about
        -- usernames. An omitted or null name must never erase a saved one.
        proposed.username := coalesce(client_username, current_profile.username);
        proposed.follows := client_follows;
    END IF;

    IF choice = 'duplicate' THEN
        -- Fork only this installation. Preserve the shared profile and its
        -- history, including when the two inputs started with the same ID.
        proposed.local_id := gen_random_uuid();
        proposed.revision := 1;
        proposed.username := client_username;
        INSERT INTO profiles (user_id, local_id, revision, username, follows)
        VALUES (account, proposed.local_id, proposed.revision, proposed.username, proposed.follows);
        UPDATE installations SET local_id = proposed.local_id
        WHERE user_id = account AND installation_id = device;
    ELSE
        proposed.revision := current_profile.revision + 1;
        UPDATE profiles SET revision = proposed.revision, username = proposed.username, follows = proposed.follows
        WHERE user_id = account AND local_id = current_profile.local_id;
    END IF;
    INSERT INTO profile_history (user_id, installation_id, decision, previous, submitted, result)
    VALUES (account, device, choice, snapshot(current_profile), submission, snapshot(proposed));
    RETURN jsonb_build_object('profile', snapshot(proposed), 'conflict', false);
END $$;

COMMIT;
