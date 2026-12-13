-- Comparison manifest: counts and timestamps only. Needs psql variable win_end (UTC day start).
SET LOCAL statement_timeout = '120s';
SET LOCAL max_parallel_workers_per_gather = 0;
SET LOCAL work_mem = '8MB';
SELECT 'time|' || now();
SELECT 'window|' || :'win_end';
SELECT 'version|' || current_setting('server_version') || '|' || (SELECT extversion FROM pg_extension WHERE extname = 'timescaledb');
SELECT 'ledger|' || count(*) || '|' || max(migration_id) || '|' || md5(string_agg(m::text, E'\n' ORDER BY migration_id)) FROM admin.schema_migrations m;
SELECT 'objects|' || count(*) || '|' || count(*) FILTER (WHERE relkind = 'v') || '|' || count(*) FILTER (WHERE relkind = 'r')
FROM pg_class c JOIN pg_namespace n ON n.oid = relnamespace WHERE nspname !~ '^(pg_|_timescaledb|information_schema|timescaledb)';
SELECT 'functions|' || count(*) || '|' || md5(string_agg(md5(prosrc), '' ORDER BY p.oid::regprocedure::text COLLATE "C"))
FROM pg_proc p JOIN pg_namespace n ON n.oid = pronamespace WHERE nspname IN ('admin','analytics','metadata','config','telemetry','reporting');
SELECT 'jobs|' || count(*) || '|' || count(*) FILTER (WHERE scheduled) FROM timescaledb_information.jobs;
SELECT 'chunks|' || hypertable_schema || '.' || hypertable_name || '|' || count(*) || '|' || count(*) FILTER (WHERE is_compressed)
FROM timescaledb_information.chunks GROUP BY hypertable_schema, hypertable_name ORDER BY 1;
-- exact counts of ordinary tables up to 256 MB
SELECT format('SELECT ''count|%s|'' || count(*) FROM %s', c.oid::regclass, c.oid::regclass)
FROM pg_class c JOIN pg_namespace n ON n.oid = relnamespace
WHERE relkind = 'r' AND nspname !~ '^(pg_|_timescaledb|information_schema|timescaledb)'
  AND pg_total_relation_size(c.oid) < 256 * 1024 ^ 2
  AND NOT EXISTS (SELECT 1 FROM timescaledb_information.hypertables h WHERE h.hypertable_schema = nspname AND h.hypertable_name = relname)
ORDER BY c.oid::regclass::text \gexec
-- hypertables: exact count of one complete recent day
SELECT format('SELECT ''day|%I.%I|'' || count(*) || ''|'' || coalesce(max(%I)::text, ''-'') FROM %I.%I WHERE %I >= %L::timestamptz - interval ''1 day'' AND %I < %L::timestamptz',
       hypertable_schema, hypertable_name, column_name, hypertable_schema, hypertable_name, column_name, :'win_end', column_name, :'win_end')
FROM timescaledb_information.dimensions
WHERE dimension_number = 1 AND column_type = 'timestamptz'::regtype AND hypertable_schema !~ '^_timescaledb'
ORDER BY hypertable_schema, hypertable_name \gexec
SELECT 'end|ok';
