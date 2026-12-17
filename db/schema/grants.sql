DO $$
BEGIN
    IF NOT EXISTS (SELECT 1 FROM pg_roles WHERE rolname = 'inspector') THEN
        CREATE ROLE inspector LOGIN PASSWORD 'NetoSQL2025';
    ELSE
        ALTER ROLE inspector LOGIN PASSWORD 'NetoSQL2025';
    END IF;
END;
$$;
GRANT ALL PRIVILEGES ON SCHEMA galanov_food TO inspector;
GRANT ALL PRIVILEGES ON ALL TABLES IN SCHEMA galanov_food TO inspector;
GRANT EXECUTE ON ALL ROUTINES IN SCHEMA galanov_food TO inspector;
GRANT USAGE ON SCHEMA exts, information_schema, pg_catalog TO inspector;
GRANT EXECUTE ON FUNCTION exts.uuid_generate_v4() TO inspector;
ALTER DEFAULT PRIVILEGES IN SCHEMA galanov_food GRANT ALL ON TABLES TO inspector;
ALTER DEFAULT PRIVILEGES IN SCHEMA galanov_food GRANT EXECUTE ON ROUTINES TO inspector;
