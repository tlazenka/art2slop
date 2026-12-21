-- psql imports the two runtime passwords from the database container only on initial setup.
\getenv api_password TV_API_PASSWORD
\getenv dashboard_password TV_DASHBOARD_PASSWORD

BEGIN;
CREATE ROLE tv_app LOGIN PASSWORD :'api_password' IN ROLE tv_api_client;
CREATE ROLE tv_reports LOGIN PASSWORD :'dashboard_password' IN ROLE tv_dashboard;
ALTER ROLE tv_reports SET default_transaction_read_only = on;
COMMIT;
