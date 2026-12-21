-- Run with psql -X -v ON_ERROR_STOP=1 in a fresh migrated test database.
-- The outer transaction removes all fixtures. Use a database owner to
-- inspect private records, including both sides of a merge.
BEGIN;
SET LOCAL plpgsql.check_asserts = on;

CREATE FUNCTION pg_temp.call_api(op text, token text, device uuid, data jsonb, wanted integer DEFAULT 200)
RETURNS jsonb LANGUAGE plpgsql AS $$
DECLARE
    response jsonb := public.tv_api(op, repeat(token, 64), device::text, data);
BEGIN
    ASSERT (response->>'status')::integer = wanted,
        format('Unexpected reply for %s. Expected %s, received %s', op, wanted, response);
    RETURN response->'body';
END $$;

DO $$
DECLARE
    device uuid := gen_random_uuid();
    restored uuid := gen_random_uuid();
    second_device uuid := gen_random_uuid();
    local_id uuid := gen_random_uuid();
    account_id uuid;
    registration jsonb := jsonb_build_object('localUserID',local_id,'newTokenHash',repeat('a',64));
    original jsonb := jsonb_build_object('localUserID',local_id,'username','One.reader-1',
                                         'follows',ARRAY['Harbor','Garden']);
    incoming jsonb := jsonb_build_object('localUserID',local_id,'username','other_2',
                                         'follows',ARRAY['Garden','Drift']);
    reply jsonb;
    item jsonb := jsonb_build_object('id',1,'occurredAt',1704067200.125,'event','play_pause',
                                    'sessionID','ABC','localUserID','legacy-7','properties','{"count":1}');
    batch jsonb := jsonb_build_object('events',jsonb_build_array(item));
    media jsonb := jsonb_build_object('contentHash',repeat('f',64),'title','Pilot',
                                       'seriesName','Garden','season',1,'episode',1);
    transcript jsonb := '{"locale":"en-US","engine":"speech_analyzer",
                          "segments":[{"startMs":10,"endMs":1200,"text":"Good morning"}]}';
    op text;
    invalid_name jsonb;
BEGIN
    FOREACH op IN ARRAY ARRAY['issue','profile','events','media','transcript','recommendations','signout'] LOOP
        PERFORM pg_temp.call_api(op, 'd',device,registration,401);
    END LOOP;
    ASSERT (SELECT count(*) FROM tv_private.accounts) = 0;
    reply := pg_temp.call_api('issue','',device,registration);
    account_id := (reply->>'userID')::uuid;
    ASSERT account_id <> local_id AND (reply->>'installationID')::uuid = device;
    PERFORM pg_temp.call_api('profile','a',restored,original,401);
    -- Simulate a pre-migration profile. No API response or newly written
    -- audit snapshot may reuse its private address.
    UPDATE tv_private.profiles SET legacy_email = 'old@example.org' WHERE user_id = account_id;
    PERFORM pg_temp.call_api('profile','a',device,original || '{"email":"new@example.org"}',400);
    FOR invalid_name IN SELECT value FROM jsonb_array_elements(
        jsonb_build_array('', 'a@b.test', '_name', 'a b', 'ñ', repeat('x',33), 123, true, '{}'::jsonb, '[]'::jsonb)
    ) LOOP
        PERFORM pg_temp.call_api('profile','a',device,original || jsonb_build_object('username',invalid_name),400);
    END LOOP;
    reply := pg_temp.call_api('profile','a',device,original);
    ASSERT reply @> '{"conflict":false,"profile":{"revision":1,"username":"One.reader-1"}}';
    ASSERT NOT (reply->'profile' ?| ARRAY['email','legacy_email']);
    ASSERT pg_temp.call_api('profile','a',device,original) = reply;

    -- Same username and local ID cannot claim someone else's account.
    reply := pg_temp.call_api('issue','',second_device,
                               registration || jsonb_build_object('newTokenHash',repeat('b',64)));
    ASSERT (reply->>'userID')::uuid <> account_id;
    PERFORM pg_temp.call_api('profile','b',second_device,
        original || '{"follows":["GARDEN","Kites","Lights"]}');
    -- A real restore presents a live bearer and gets a separate credential.
    reply := pg_temp.call_api('issue','a',restored,
                               registration || jsonb_build_object('newTokenHash',repeat('c',64)));
    ASSERT (reply->>'userID')::uuid = account_id;
    PERFORM pg_temp.call_api('profile','c',device,original,401);
    ASSERT (SELECT count(*) FROM tv_private.installations WHERE user_id = account_id) = 2;
    -- A restored installation without the name can retrieve it on the same
    -- account. Existing clients cannot silently clear it by sending null.
    reply := pg_temp.call_api('profile','c',restored,original - 'username');
    ASSERT reply @> '{"conflict":false,"profile":{"revision":1,"username":"One.reader-1"}}';
    ASSERT pg_temp.call_api('profile','c',restored,original || '{"username":null}') = reply;

    reply := pg_temp.call_api('recommendations','a',device,'{}');
    ASSERT reply->'recommendations' =
        '[{"seriesName":"Kites","score":0.25},{"seriesName":"Lights","score":0.25}]'::jsonb;
    -- Missing revision shows a proposal only. A fresh edit can unfollow.
    reply := pg_temp.call_api('profile','c',restored,incoming);
    ASSERT reply @> '{"conflict":true,"profile":{"revision":1,"username":"One.reader-1",
                   "follows":["Garden","Harbor","Drift"]}}';
    ASSERT (SELECT count(*) FROM tv_private.profile_history WHERE user_id = account_id) = 1;
    reply := pg_temp.call_api('profile','a',device,(original - 'username') || '{"expectedRevision":1,"follows":["Harbor"]}');
    ASSERT reply#>'{profile,follows}' = '["Harbor"]';
    ASSERT reply#>>'{profile,username}' = 'One.reader-1';
    ASSERT pg_temp.call_api('recommendations','a',device,'{}') = '{"recommendations":[]}';
    -- Reject an intervening write until the user sees the new revision.
    reply := pg_temp.call_api('profile','c',restored,incoming || '{"resolution":"merge","expectedRevision":1}');
    ASSERT reply @> '{"conflict":true,"profile":{"revision":2}}';
    reply := pg_temp.call_api('profile','c',restored,incoming || '{"resolution":"merge","expectedRevision":2}');
    ASSERT reply @> '{"conflict":false,"profile":{"revision":3,"username":"One.reader-1",
                  "follows":["Garden","Harbor","Drift"]}}';
    ASSERT pg_temp.call_api('profile','c',restored,
        incoming || '{"resolution":"merge","expectedRevision":2}') = reply;
    ASSERT EXISTS (
        SELECT FROM tv_private.profile_history h
        WHERE h.user_id = account_id AND h.decision = 'merge'
          AND h.previous->'follows' = '["Harbor"]' AND h.previous->>'username' = 'One.reader-1'
          AND h.submitted->>'username' = 'other_2' AND h.result = reply->'profile'
    );
    reply := pg_temp.call_api('profile','c',restored,incoming || '{"resolution":"duplicate","expectedRevision":3}');
    ASSERT reply @> '{"conflict":false,"profile":{"revision":1,"username":"other_2"}}';
    ASSERT pg_temp.call_api('profile','c',restored,
        incoming || '{"resolution":"duplicate","expectedRevision":3}') = reply;
    ASSERT (reply#>>'{profile,localUserID}')::uuid <> local_id;
    ASSERT (SELECT count(*) FROM tv_private.profiles WHERE user_id = account_id) = 2;
    ASSERT (SELECT count(DISTINCT i.local_id) FROM tv_private.installations i WHERE user_id = account_id) = 2;
    ASSERT (SELECT count(*) FROM tv_private.profiles WHERE user_id = account_id AND revision = 3) = 1;

    ASSERT (SELECT count(*) FROM tv_private.profiles WHERE user_id = account_id AND legacy_email IS NOT NULL) = 1;
    ASSERT NOT EXISTS (SELECT FROM tv_private.profile_history h
                        WHERE (h.previous || h.submitted || h.result) ?| ARRAY['email','legacy_email']);

    -- Backed-up SQLite rows and repeated requests do not inflate analytics.
    PERFORM pg_temp.call_api('events','a',device,batch);
    PERFORM pg_temp.call_api('events','a',device,batch);
    PERFORM pg_temp.call_api('events','c',restored,batch);
    PERFORM pg_temp.call_api('events','b',second_device,batch);
    ASSERT (SELECT count(*) FROM tv_private.events WHERE session_id = 'ABC' AND source_user_id = 'legacy-7'
           AND properties->'count' = '1' AND occurred_at = '2024-01-01 00:00:00.125+00') = 2;
    PERFORM pg_temp.call_api('events','a',device,jsonb_build_object('events',
        jsonb_build_array(item || '{"id":2}', item || '{"event":"changed"}')),409);
    PERFORM pg_temp.call_api('events','a',device,jsonb_build_object('events',
        jsonb_build_array(item || '{"id":2}', item || '{"id":3,"properties":"not-json"}')),400);
    ASSERT (SELECT count(*) FROM tv_private.events) = 2;

    -- An invalid transcript rolls back the catalog insert. A later valid
    -- upload can fill the transcript for an already known show.
    PERFORM pg_temp.call_api('media','a',device,media || jsonb_build_object('transcript',
        transcript || '{"segments":[{"startMs":10,"endMs":5,"text":"bad"}]}'),400);
    ASSERT (SELECT count(*) FROM tv_private.shows) = 0;
    PERFORM pg_temp.call_api('media','a',device,media);
    ASSERT pg_temp.call_api('transcript','b',second_device,media) = '{"transcript":null}';
    PERFORM pg_temp.call_api('media','a',device,media || jsonb_build_object('transcript',transcript));
    PERFORM pg_temp.call_api('media','b',second_device,media || '{"title":"Renamed"}'
        || jsonb_build_object('transcript',transcript || '{"locale":"de-DE"}'));
    ASSERT pg_temp.call_api('transcript','b',second_device,media) = jsonb_build_object('transcript',transcript);
    ASSERT (SELECT count(*) FROM tv_private.library) = 2;

    PERFORM pg_temp.call_api('signout','a',device,'{}');
    PERFORM pg_temp.call_api('events','a',device,batch,401);
    PERFORM pg_temp.call_api('issue','a',restored,registration,401);
    PERFORM pg_temp.call_api('recommendations','c',restored,'{}');
    UPDATE tv_private.credentials SET expires_at = now() - interval '1 hour' WHERE token_hash = repeat('c',64);
    PERFORM pg_temp.call_api('recommendations','c',restored,'{}',401);
END $$;

-- Keep the notifications in sync if the dashboard views gain new sources.
DO $$
DECLARE
    source regclass;
BEGIN
    FOR source IN
        SELECT DISTINCT format('%I.%I', table_schema, table_name)::regclass
        FROM information_schema.view_table_usage
        WHERE view_schema = 'public' AND view_name IN ('tv_summary', 'tv_daily_events')
          AND table_schema = 'tv_private'
    LOOP
        ASSERT EXISTS (
            SELECT FROM pg_trigger
            WHERE tgrelid = source AND tgfoid = 'tv_private.notify_dashboard_change()'::regprocedure
              AND tgenabled IN ('O', 'A')
              AND tgtype = 60  -- AFTER STATEMENT with INSERT (4), DELETE (8), UPDATE (16), TRUNCATE (32)
        ), format('Missing dashboard notifications on %s', source);
    END LOOP;
END $$;

SET LOCAL ROLE tv_dashboard;
DO $$
BEGIN
    ASSERT NOT has_schema_privilege('tv_private', 'USAGE');
    ASSERT NOT has_function_privilege('public.tv_api(text,text,text,jsonb)', 'EXECUTE');
    ASSERT EXISTS (SELECT FROM public.tv_summary WHERE users = 2 AND installations = 3
                    AND events = 2 AND shows = 1 AND transcripts = 1);
    ASSERT EXISTS (SELECT FROM public.tv_daily_events WHERE day = date '2024-01-01'
                   AND event_name = 'play_pause' AND users = 2 AND installations = 2 AND event_count = 2);
END $$;

SET LOCAL ROLE tv_api_client;
DO $$
BEGIN
    ASSERT NOT has_schema_privilege('tv_private', 'USAGE');
    ASSERT NOT has_table_privilege('public.tv_summary','SELECT');
    ASSERT public.tv_api('events','',gen_random_uuid()::text,'{}')->>'status' = '401';
END $$;

RESET ROLE;

-- Exercise the same JSON properties that the Swift analytics collector saves.
CREATE FUNCTION pg_temp.episode_event(id int, series text, episode int,
    kind text DEFAULT 'play_episode', extra jsonb DEFAULT '{}') RETURNS jsonb
LANGUAGE sql AS $$
    SELECT jsonb_build_object('id', id, 'occurredAt', 1704067200 + id, 'event', kind, 'properties',
        (jsonb_build_object('series_name', series, 'season', 1, 'episode', episode) || extra)::text)
$$;

DO $$
DECLARE
    viewer uuid := gen_random_uuid();
    peer uuid := gen_random_uuid();
    restored uuid := gen_random_uuid();
    identity uuid := gen_random_uuid();
    neighbor uuid;
    batch jsonb;
    ranked jsonb;
BEGIN
    PERFORM pg_temp.call_api('issue','',viewer,jsonb_build_object(
        'localUserID',gen_random_uuid(),'newTokenHash',repeat('d',64)));
    neighbor := (pg_temp.call_api('issue','',peer,jsonb_build_object(
        'localUserID',identity,'newTokenHash',repeat('e',64)))->>'userID')::uuid;
    PERFORM pg_temp.call_api('events','d',viewer,jsonb_build_object('events',jsonb_build_array(
        pg_temp.episode_event(1,'Anchor',1),
        pg_temp.episode_event(2,'Already watched',1,'episode_finished'))));
    ASSERT pg_temp.call_api('recommendations','d',viewer,'{}') = '{"recommendations":[]}';

    -- Neither viewer follows anything. Compare a 1/1 series with a 1/2
    -- series, and two unfinished series with different measured watch times.
    batch := jsonb_build_object('events',jsonb_build_array(
        pg_temp.episode_event(1,' ANCHOR ',1,'play_episode','{"origin":"manual"}'),
        pg_temp.episode_event(2,'Already watched',1),
        pg_temp.episode_event(3,'Complete',1),
        pg_temp.episode_event(4,'Complete',1,'episode_finished'),
        pg_temp.episode_event(5,'Partial',1),
        pg_temp.episode_event(6,'Partial',1,'episode_finished'),
        pg_temp.episode_event(7,'Partial',2),
        pg_temp.episode_event(8,'Long',1,'playback_time','{"media_kind":"audio","seconds":600}'),
        pg_temp.episode_event(9,'Short',1,'playback_time','{"media_kind":"video","seconds":60}'),
        pg_temp.episode_event(10,'Start',1),
        pg_temp.episode_event(11,'Automatic',1,'play_episode','{"origin":"autoplay"}'),
        pg_temp.episode_event(12,'Invalid',1,'playback_time','{"seconds":"oops"}'),
        pg_temp.episode_event(13,'Missing',1,'play_episode','{"season":null}'),
        pg_temp.episode_event(14,'Negative',-1),
        pg_temp.episode_event(15,'Huge',1,'play_episode','{"episode":12345678901234567890}'),
        pg_temp.episode_event(16,'',1),
        pg_temp.episode_event(17,'Unrelated',1,'search'),
        jsonb_build_object('id',18,'occurredAt',1704067218,'event','playback_time',
            'properties','{"media_title":"Private movie","media_kind":"video","seconds":600}')));
    PERFORM pg_temp.call_api('events','e',peer,batch);
    ranked := pg_temp.call_api('recommendations','d',viewer,'{}');
    ASSERT jsonb_path_query_array(ranked, '$.recommendations[*].seriesName') =
        '["Complete","Partial","Long","Short","Start"]'::jsonb, ranked::text;
    ASSERT (ranked#>>'{recommendations,0,score}')::numeric > (ranked#>>'{recommendations,1,score}')::numeric;
    ASSERT (ranked#>>'{recommendations,2,score}')::numeric > (ranked#>>'{recommendations,3,score}')::numeric;

    -- A restored batch, a replay and repeated finishes cannot inflate the
    -- number of episodes sampled or finished, or add an extra neighbor.
    PERFORM pg_temp.call_api('issue','e',restored,jsonb_build_object(
        'localUserID',identity,'newTokenHash',repeat('f',64)));
    PERFORM pg_temp.call_api('events','f',restored,batch);
    PERFORM pg_temp.call_api('events','f',restored,jsonb_build_object('events',jsonb_build_array(
        pg_temp.episode_event(19,'Complete',1,'play_episode','{"origin":"replay"}'),
        pg_temp.episode_event(20,'Partial',1,'episode_finished'),
        pg_temp.episode_event(21,'Partial',1,'episode_finished'))));
    ASSERT pg_temp.call_api('recommendations','d',viewer,'{}') = ranked;
    ASSERT (SELECT watched_seconds = 600 FROM tv_private.episode_history
            WHERE user_id = neighbor AND series = 'long');

    -- Multiple playback intervals saturate. After the viewer samples the
    -- first suggestion it disappears, even before a follow or finish.
    PERFORM pg_temp.call_api('events','e',peer,jsonb_build_object('events',jsonb_build_array(
        pg_temp.episode_event(22,'Long',1,'playback_time','{"media_kind":"audio","seconds":900}'))));
    ASSERT (SELECT watched_seconds = 1200 FROM tv_private.episode_history
            WHERE user_id = neighbor AND series = 'long');
    PERFORM pg_temp.call_api('events','d',viewer,jsonb_build_object('events',jsonb_build_array(
        pg_temp.episode_event(3,'complete',1))));
    ranked := pg_temp.call_api('recommendations','d',viewer,'{}');
    ASSERT jsonb_path_query_array(ranked, '$.recommendations[*].seriesName') =
        '["Partial","Long","Short","Start"]'::jsonb, ranked::text;
END $$;

-- Compare peers with different evidence for the same interest. Neither
-- follows the viewer's series. Both recommend a single follow of equal weight.
DO $$
DECLARE
    devices uuid[] := ARRAY[gen_random_uuid(), gen_random_uuid(), gen_random_uuid()];
    names text[] := ARRAY['Common interest', 'Brief sample', 'Finished episode'];
    profile uuid;
    ranked jsonb;
BEGIN
    FOR i IN 1..3 LOOP
        profile := gen_random_uuid();
        PERFORM pg_temp.call_api('issue','',devices[i],jsonb_build_object(
            'localUserID',profile,'newTokenHash',repeat(i::text,64)));
        PERFORM pg_temp.call_api('profile',i::text,devices[i],jsonb_build_object(
            'localUserID',profile,'follows',jsonb_build_array(names[i])));
    END LOOP;
    PERFORM pg_temp.call_api('events','2',devices[2],jsonb_build_object('events',jsonb_build_array(
        pg_temp.episode_event(1,names[1],1))));
    PERFORM pg_temp.call_api('events','3',devices[3],jsonb_build_object('events',jsonb_build_array(
        pg_temp.episode_event(1,names[1],1), pg_temp.episode_event(2,names[1],1,'episode_finished'))));
    ranked := pg_temp.call_api('recommendations','1',devices[1],'{}');
    ASSERT jsonb_path_query_array(ranked, '$.recommendations[*].seriesName') =
        '["Finished episode","Brief sample"]'::jsonb, ranked::text;
END $$;
ROLLBACK;
