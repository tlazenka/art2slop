-- Safe to reapply to a running database as the schema owner.
BEGIN;

-- All listeners can see the payload. Send only an invalidation and read the
-- aggregates through the existing views. PostgreSQL coalesces identical
-- notifications within a transaction and delivers them only after commit.
CREATE OR REPLACE FUNCTION tv_private.notify_dashboard_change() RETURNS trigger
LANGUAGE plpgsql SET search_path = pg_catalog, pg_temp AS $$
BEGIN
    PERFORM pg_notify('tv_dashboard_changed', '');
    RETURN NULL;
END $$;
REVOKE ALL ON FUNCTION tv_private.notify_dashboard_change() FROM PUBLIC;

CREATE OR REPLACE TRIGGER dashboard_changed
AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON tv_private.accounts
FOR EACH STATEMENT EXECUTE FUNCTION tv_private.notify_dashboard_change();

CREATE OR REPLACE TRIGGER dashboard_changed
AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON tv_private.installations
FOR EACH STATEMENT EXECUTE FUNCTION tv_private.notify_dashboard_change();

CREATE OR REPLACE TRIGGER dashboard_changed
AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON tv_private.events
FOR EACH STATEMENT EXECUTE FUNCTION tv_private.notify_dashboard_change();

CREATE OR REPLACE TRIGGER dashboard_changed
AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON tv_private.shows
FOR EACH STATEMENT EXECUTE FUNCTION tv_private.notify_dashboard_change();

CREATE OR REPLACE TRIGGER dashboard_changed
AFTER INSERT OR UPDATE OR DELETE OR TRUNCATE ON tv_private.transcripts
FOR EACH STATEMENT EXECUTE FUNCTION tv_private.notify_dashboard_change();
COMMIT;
