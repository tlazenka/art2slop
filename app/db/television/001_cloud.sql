-- Apply once to a dedicated database as a trusted schema owner with CREATEROLE.
-- Runtime logins inherit one of the two group roles. Neither owns objects.
BEGIN;

DO $$
BEGIN
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'tv_api_client') THEN
        CREATE ROLE tv_api_client NOLOGIN;
    END IF;
    IF NOT EXISTS (SELECT FROM pg_roles WHERE rolname = 'tv_dashboard') THEN
        CREATE ROLE tv_dashboard NOLOGIN;
    END IF;
END $$;

CREATE SCHEMA tv_private;
REVOKE ALL ON SCHEMA tv_private FROM PUBLIC;
SET LOCAL search_path = pg_catalog, tv_private, pg_temp;

CREATE TABLE tv_private.accounts (
    user_id uuid PRIMARY KEY DEFAULT gen_random_uuid(),
    created_at timestamptz NOT NULL DEFAULT now()
);

-- IDs supplied by the app are scoped to a server account. Neither a local
-- identifier nor an unverified email grants access to an existing account.
CREATE TABLE tv_private.profiles (
    user_id uuid REFERENCES accounts,
    local_id uuid,
    revision bigint NOT NULL DEFAULT 0,
    email text,
    follows text[] NOT NULL DEFAULT '{}',
    PRIMARY KEY (user_id, local_id)
);

CREATE TABLE tv_private.installations (
    user_id uuid,
    installation_id uuid,
    local_id uuid NOT NULL,
    PRIMARY KEY (user_id, installation_id),
    FOREIGN KEY (user_id, local_id) REFERENCES profiles
);

-- Only a digest ever crosses the database boundary. Future rotation can
-- retire one credential and issue another without changing its installation.
CREATE TABLE tv_private.credentials (
    token_hash text PRIMARY KEY CHECK (token_hash ~ '^[0-9a-f]{64}$'),
    user_id uuid NOT NULL,
    installation_id uuid NOT NULL,
    issued_at timestamptz NOT NULL DEFAULT now(),
    expires_at timestamptz,
    refresh_hash text UNIQUE CHECK (refresh_hash ~ '^[0-9a-f]{64}$'),
    revoked_at timestamptz,
    FOREIGN KEY (user_id, installation_id) REFERENCES installations
);

-- The app role can only append via tv_api. Store all three images so the
-- two inputs can be reconstructed even after the merged profile changes.
CREATE TABLE tv_private.profile_history (
    change_id bigint GENERATED ALWAYS AS IDENTITY PRIMARY KEY,
    changed_at timestamptz NOT NULL DEFAULT now(),
    user_id uuid NOT NULL,
    installation_id uuid NOT NULL,
    decision text NOT NULL CHECK (decision IN ('sync','merge','duplicate')),
    previous jsonb NOT NULL,
    submitted jsonb NOT NULL,
    result jsonb NOT NULL,
    FOREIGN KEY (user_id, installation_id) REFERENCES installations
);
CREATE INDEX ON tv_private.profile_history (user_id, change_id);

CREATE TABLE tv_private.events (
    user_id uuid,
    installation_id uuid,
    source_id bigint CHECK (source_id > 0),
    local_id uuid NOT NULL,
    -- Original SQLite metadata is observational, never an authorization key.
    session_id text CHECK (length(session_id) <= 256),
    source_user_id text CHECK (length(source_user_id) <= 256),
    occurred_at timestamptz NOT NULL,
    event_name text NOT NULL CHECK (event_name ~ '^[a-zA-Z][a-zA-Z0-9_]{0,39}$'),
    properties jsonb NOT NULL CHECK (jsonb_typeof(properties) = 'object'),
    fingerprint bytea NOT NULL,
    PRIMARY KEY (user_id, installation_id, source_id),
    FOREIGN KEY (user_id, installation_id) REFERENCES installations,
    FOREIGN KEY (user_id, local_id) REFERENCES profiles,
    -- Also recognize a log restored on a new installation of the same account.
    UNIQUE (user_id, fingerprint)
);
CREATE INDEX ON tv_private.events (occurred_at, event_name);

-- Equal bytes share one catalog item and one completed transcript. Per-user
-- associations remain distinct and the API never returns another user's data
-- alongside a transcript.
CREATE TABLE tv_private.shows (
    content_hash text PRIMARY KEY CHECK (content_hash ~ '^[0-9a-f]{64}$'),
    title text NOT NULL CHECK (length(btrim(title)) BETWEEN 1 AND 1024),
    series_name text CHECK (length(series_name) <= 512),
    season integer CHECK (season >= 0),
    episode integer CHECK (episode >= 0)
);
CREATE TABLE tv_private.library (
    user_id uuid,
    local_id uuid,
    content_hash text REFERENCES shows,
    PRIMARY KEY (user_id, local_id, content_hash),
    FOREIGN KEY (user_id, local_id) REFERENCES profiles
);
CREATE TABLE tv_private.transcripts (
    content_hash text PRIMARY KEY REFERENCES shows,
    transcript jsonb NOT NULL
);

CREATE FUNCTION tv_private.snapshot(p profiles) RETURNS jsonb
LANGUAGE sql IMMUTABLE AS $$
    SELECT jsonb_strip_nulls(jsonb_build_object(
        'localUserID', p.local_id, 'revision', p.revision, 'email', p.email, 'follows', p.follows
    ))
$$;

CREATE FUNCTION tv_private.sync_profile(account uuid, device uuid, input jsonb)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
    current_profile profiles;
    proposed profiles;
    client_id uuid := (input->>'localUserID')::uuid;
    client_email text := btrim(input->>'email');
    client_follows text[];
    submission jsonb;
    expected bigint := (input->>'expectedRevision')::bigint;
    choice text := coalesce(input->>'resolution', 'sync');
    stale boolean;
BEGIN
    IF client_id IS NULL OR choice NOT IN ('sync','merge','duplicate')
       OR (client_email IS NOT NULL AND (octet_length(client_email) > 254
            OR client_email !~ '^[^@[:space:][:cntrl:]]+@[[:alnum:]]+(-+[[:alnum:]]+)*([.][[:alnum:]]+(-+[[:alnum:]]+)*)+$'))
       OR jsonb_typeof(input->'follows') IS DISTINCT FROM 'array'
       OR jsonb_array_length(input->'follows') > 10000
       OR EXISTS (SELECT FROM jsonb_array_elements(input->'follows') f
                  WHERE jsonb_typeof(f) <> 'string' OR length(btrim(f #>> '{}')) NOT BETWEEN 1 AND 512)
    THEN RAISE invalid_parameter_value; END IF;

    client_follows := ARRAY(SELECT DISTINCT btrim(name)
        FROM jsonb_array_elements_text(input->'follows') name ORDER BY 1);
    submission := jsonb_strip_nulls(jsonb_build_object('localUserID',client_id, 'email',client_email,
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
       AND client_email IS NOT DISTINCT FROM current_profile.email
       AND client_follows = current_profile.follows THEN
        RETURN jsonb_build_object('profile', snapshot(current_profile), 'conflict', false);
    END IF;

    stale := expected IS DISTINCT FROM current_profile.revision
             AND NOT (expected IS NULL AND current_profile.revision = 0 AND choice = 'sync');
    proposed := current_profile;
    -- A stale confirmation is only a preview. The client has to present the
    -- new proposal again. Deliberate unfollows succeed on matching revisions.
    IF stale OR choice = 'merge' OR (choice = 'sync' AND client_id <> current_profile.local_id) THEN
        proposed.email := coalesce(current_profile.email, client_email);
        proposed.follows := ARRAY(SELECT DISTINCT name
            FROM unnest(current_profile.follows || client_follows) name ORDER BY 1);
        IF stale OR choice = 'sync' THEN
            RETURN jsonb_build_object('profile', snapshot(proposed), 'conflict', true);
        END IF;
    ELSE
        proposed.email := client_email;
        proposed.follows := client_follows;
    END IF;

    IF choice = 'duplicate' THEN
        -- Fork only this installation. Preserve the shared profile and its
        -- history, including when the two inputs started with the same ID.
        proposed.local_id := gen_random_uuid();
        proposed.revision := 1;
        INSERT INTO profiles SELECT proposed.*;
        UPDATE installations SET local_id = proposed.local_id
        WHERE user_id = account AND installation_id = device;
    ELSE
        proposed.revision := current_profile.revision + 1;
        UPDATE profiles SET revision = proposed.revision, email = proposed.email, follows = proposed.follows
        WHERE user_id = account AND local_id = current_profile.local_id;
    END IF;
    INSERT INTO profile_history (user_id, installation_id, decision, previous, submitted, result)
    VALUES (account, device, choice, snapshot(current_profile), submission, snapshot(proposed));
    RETURN jsonb_build_object('profile', snapshot(proposed), 'conflict', false);
END $$;

CREATE FUNCTION tv_private.save_events(owner installations, input jsonb) RETURNS void
LANGUAGE plpgsql AS $$
BEGIN
    IF jsonb_typeof(input->'events') IS DISTINCT FROM 'array'
       OR jsonb_array_length(input->'events') > 100
       OR EXISTS (SELECT FROM jsonb_array_elements(input->'events') e
          WHERE jsonb_typeof(e->'id') IS DISTINCT FROM 'number'
             OR jsonb_typeof(e->'occurredAt') IS DISTINCT FROM 'number'
             OR jsonb_typeof(e->'properties') IS DISTINCT FROM 'string'
             OR jsonb_typeof(e->'event') IS DISTINCT FROM 'string')
    THEN RAISE invalid_parameter_value; END IF;

    -- Every request is one transaction. A matching retry is harmless.
    -- Reusing a source ID with changed data fails the whole batch.
    INSERT INTO events (user_id, installation_id, source_id, local_id, session_id, source_user_id,
                        occurred_at, event_name, properties, fingerprint)
    SELECT owner.user_id, owner.installation_id, id, owner.local_id, "sessionID", "localUserID",
           to_timestamp("occurredAt"), event, properties::jsonb,
           sha256(convert_to(jsonb_build_array(
               id, "occurredAt", "sessionID", "localUserID", event, properties::jsonb
           )::text, 'UTF8'))
    FROM jsonb_to_recordset(input->'events') AS e(
        id bigint, "occurredAt" double precision, "sessionID" text, "localUserID" text, event text, properties text
    )
    ON CONFLICT (user_id, fingerprint) DO NOTHING;
END $$;

CREATE FUNCTION tv_private.save_media(owner installations, input jsonb) RETURNS void
LANGUAGE plpgsql AS $$
DECLARE
    hash text := input->>'contentHash';
    doc jsonb := nullif(input->'transcript', 'null'::jsonb);
BEGIN
    IF jsonb_typeof(input->'title') IS DISTINCT FROM 'string' THEN RAISE invalid_parameter_value; END IF;

    INSERT INTO shows (content_hash, title, series_name, season, episode)
    VALUES (hash, input->>'title', input->>'seriesName', (input->>'season')::integer, (input->>'episode')::integer)
    ON CONFLICT DO NOTHING;
    INSERT INTO library VALUES (owner.user_id, owner.local_id, hash) ON CONFLICT DO NOTHING;
    IF doc IS NULL THEN RETURN; END IF;

    IF jsonb_typeof(doc->'locale') IS DISTINCT FROM 'string' OR length(doc->>'locale') NOT BETWEEN 2 AND 35
       OR coalesce(doc->>'engine','') NOT IN ('speech_analyzer','sf_speech_recognizer')
       OR jsonb_typeof(doc->'segments') IS DISTINCT FROM 'array' OR jsonb_array_length(doc->'segments') = 0
       OR doc - ARRAY['locale','engine','segments'] <> '{}'
       OR EXISTS (SELECT FROM jsonb_array_elements(doc->'segments') s
          WHERE s - ARRAY['startMs','endMs','text'] <> '{}'
             OR jsonb_typeof(s->'startMs') IS DISTINCT FROM 'number'
             OR jsonb_typeof(s->'endMs') IS DISTINCT FROM 'number'
             OR (s->>'startMs')::bigint < 0 OR (s->>'endMs')::bigint < (s->>'startMs')::bigint
             OR jsonb_typeof(s->'text') IS DISTINCT FROM 'string' OR s->>'text' !~ '[^[:space:]]')
    THEN RAISE invalid_parameter_value; END IF;

    INSERT INTO transcripts VALUES (hash, doc) ON CONFLICT DO NOTHING;
END $$;

-- User-based collaborative filtering. Compute a Jaccard weight for every
-- neighbor with a shared follow, then sum those weights for unseen series.
-- Multiple installs of the same account cannot cast extra votes.
CREATE FUNCTION tv_private.recommendations(owner installations) RETURNS jsonb
LANGUAGE sql STABLE AS $$
    WITH active AS (
        SELECT DISTINCT user_id, local_id FROM installations
    ), preferences AS (
        SELECT user_id, lower(name) AS series, min(name) AS label
        FROM active JOIN profiles USING (user_id, local_id)
        CROSS JOIN LATERAL unnest(follows) name
        WHERE user_id <> owner.user_id OR local_id = owner.local_id
        GROUP BY user_id, lower(name)
    ), mine AS (
        SELECT series FROM preferences WHERE user_id = owner.user_id
    ), neighbors AS (
        SELECT p.user_id, count(m.series)::float8 /
               (count(*) + (SELECT count(*) FROM mine) - count(m.series)) AS weight
        FROM preferences p LEFT JOIN mine m USING (series)
        WHERE p.user_id <> owner.user_id GROUP BY p.user_id HAVING count(m.series) > 0
    ), ranked AS (
        SELECT min(p.label) AS "seriesName", sum(n.weight) AS score
        FROM neighbors n JOIN preferences p USING (user_id)
        WHERE NOT EXISTS (SELECT FROM mine m WHERE m.series = p.series)
        GROUP BY p.series ORDER BY score DESC, "seriesName" LIMIT 10
    )
    SELECT jsonb_build_object('recommendations', coalesce(jsonb_agg(r ORDER BY score DESC, "seriesName"), '[]'))
    FROM ranked r
$$;

-- The transport binds four values. Only first registration may omit a
-- credential. Restoring from Keychain may use a token from a different
-- installation to enroll this one, but never to access ordinary routes.
CREATE FUNCTION public.tv_api(operation text, token_hash text, installation_id text, payload jsonb)
RETURNS jsonb LANGUAGE plpgsql SECURITY DEFINER
SET search_path = pg_catalog, tv_private, pg_temp AS $$
DECLARE
    device uuid;
    owner installations;
    body jsonb := '{}';
BEGIN
    device := installation_id::uuid;
    IF device IS NULL OR jsonb_typeof(payload) IS DISTINCT FROM 'object' THEN
        RAISE invalid_parameter_value;
    END IF;
    IF operation = 'issue' AND token_hash = '' THEN
        INSERT INTO accounts DEFAULT VALUES RETURNING user_id INTO owner.user_id;
        owner.local_id := (payload->>'localUserID')::uuid;
        INSERT INTO profiles (user_id, local_id) VALUES (owner.user_id, owner.local_id);
    ELSE
        SELECT i.* INTO owner
        FROM credentials c JOIN installations i USING (user_id, installation_id)
        WHERE c.token_hash = $2 AND c.revoked_at IS NULL
          AND (c.expires_at IS NULL OR c.expires_at > clock_timestamp())
          AND (operation = 'issue' OR i.installation_id = device)
        FOR UPDATE OF c, i;
        IF NOT FOUND THEN RETURN '{"status":401,"body":{"error":"unauthorized"}}'; END IF;
    END IF;

    CASE operation
        WHEN 'issue' THEN
            INSERT INTO installations VALUES (owner.user_id, device, owner.local_id) ON CONFLICT DO NOTHING;
            INSERT INTO credentials (token_hash, user_id, installation_id)
            VALUES (payload->>'newTokenHash', owner.user_id, device);
            body := jsonb_build_object('userID', owner.user_id, 'installationID', device);
        WHEN 'signout' THEN
            UPDATE credentials c SET revoked_at = clock_timestamp() WHERE c.token_hash = $2;
        WHEN 'profile' THEN body := sync_profile(owner.user_id, device, payload);
        WHEN 'events' THEN PERFORM save_events(owner, payload);
        WHEN 'media' THEN PERFORM save_media(owner, payload);
        WHEN 'transcript' THEN
            IF coalesce(payload->>'contentHash','') !~ '^[0-9a-f]{64}$' THEN RAISE invalid_parameter_value; END IF;
            body := jsonb_build_object('transcript',
                (SELECT transcript FROM transcripts WHERE content_hash = payload->>'contentHash'));
        WHEN 'recommendations' THEN body := recommendations(owner);
        ELSE RETURN '{"status":404,"body":{"error":"unknown_operation"}}';
    END CASE;
    RETURN jsonb_build_object('status', 200, 'body', body);
EXCEPTION
    WHEN unique_violation THEN RETURN '{"status":409,"body":{"error":"identity_conflict"}}';
    WHEN data_exception OR integrity_constraint_violation THEN
        RETURN '{"status":400,"body":{"error":"invalid_input"}}';
END $$;

REVOKE ALL ON FUNCTION public.tv_api(text,text,text,jsonb) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION public.tv_api(text,text,text,jsonb) TO tv_api_client;

-- No email, device IDs, event properties, raw transcripts or credentials
-- enter the operator's queryable schema.
CREATE VIEW public.tv_daily_events WITH (security_barrier = true) AS
    SELECT (occurred_at AT TIME ZONE 'UTC')::date AS day, event_name,
           count(*) AS event_count, count(DISTINCT user_id) AS users,
           count(DISTINCT (user_id, installation_id)) AS installations
    FROM events GROUP BY 1, 2;

CREATE VIEW public.tv_summary WITH (security_barrier = true) AS
    SELECT (SELECT count(*) FROM accounts) AS users,
           (SELECT count(*) FROM installations) AS installations,
           (SELECT count(*) FROM events) AS events,
           (SELECT count(*) FROM shows) AS shows,
           (SELECT count(*) FROM transcripts) AS transcripts;
GRANT SELECT ON public.tv_daily_events, public.tv_summary TO tv_dashboard;
COMMIT;
