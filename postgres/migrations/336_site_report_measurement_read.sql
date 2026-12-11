-- ============================================================================
-- Migration 336
-- Create report (ADR-025): the 1-minute Power / Temperature read in every
-- environment that runs reports.
--
-- WHY
--   The report engine (app/src/report_engine/ems_loader.py) reads Power and
--   Temperature through analytics.get_portal_asset_measurements_1m. That
--   function was created by migration 312 together with the Reports export
--   objects, and 309 / 312 are staging|test only (the export is not approved
--   for production). Without it migrations 328-330 apply, but every report
--   attempt that needs Power or Temperature fails.
--
-- OBJECT
--   analytics.get_portal_asset_measurements_1m: exactly the migration 312
--   definition (app/tests/test_site_report_measurement_read_manifest.py pins
--   the text), owner and grants. Where 312 is applied (staging, test) this
--   replaces the function with itself and keeps its existing grants. No
--   export table, column or function is created.
--
-- Read-only, portal-scoped function. No data, job or configuration change.
--
-- Rollback (only where 312 is NOT applied, after reports are disabled):
-- DROP FUNCTION analytics.get_portal_asset_measurements_1m(BIGINT, UUID, UUID,
-- TEXT[], TEXT[], TIMESTAMPTZ, TIMESTAMPTZ, TIMESTAMPTZ).
-- ============================================================================

DO $pre$
BEGIN
    IF to_regprocedure('analytics.analytics_point_source_scale(uuid, uuid)') IS NULL
       OR to_regprocedure('analytics.get_analytics_point_resolution_floors(timestamptz)') IS NULL
       OR to_regprocedure('telemetry.resolve_site_capture_bucket(uuid, timestamptz)') IS NULL
       OR to_regprocedure('admin.portal_user_can_access_site(bigint, uuid)') IS NULL
       OR to_regprocedure('admin.list_accessible_assets(bigint)') IS NULL THEN
        RAISE EXCEPTION 'Migration 336 precondition failed: a helper function (migration 292, the capture-policy resolver or portal access) is missing.';
    END IF;
END;
$pre$;


CREATE OR REPLACE FUNCTION analytics.get_portal_asset_measurements_1m
(
    p_portal_user_id BIGINT,
    p_site_id        UUID,
    p_asset_id       UUID,
    p_parameters     TEXT[],
    p_qualifiers     TEXT[],
    p_from           TIMESTAMPTZ,
    p_to             TIMESTAMPTZ,
    p_as_of          TIMESTAMPTZ
)
RETURNS TABLE
(
    bucket_start   TIMESTAMPTZ,
    series_indexes INTEGER[],
    vals           DOUBLE PRECISION[]
)
LANGUAGE plpgsql
SECURITY DEFINER
STABLE
SET search_path TO pg_catalog, analytics, admin, metadata, telemetry, config
AS $function$
DECLARE
    c_origin     CONSTANT TIMESTAMPTZ := TIMESTAMPTZ '2000-01-01 00:00:00+00';
    c_minute     CONSTANT INTERVAL := INTERVAL '1 minute';
    c_max_window CONSTANT INTERVAL := INTERVAL '15 days';
    c_max_points CONSTANT INTEGER := 200;
    v_now          TIMESTAMPTZ;
    v_org          UUID;
    v_grid_from    TIMESTAMPTZ;
    v_grid_to      TIMESTAMPTZ;
    v_policy_from  TIMESTAMPTZ;
    v_capture      INTEGER;
    v_capture_n    INTEGER;
    v_policy_gap   BOOLEAN;
    v_floor        TIMESTAMPTZ;
    v_i            INTEGER;
    v_point        UUID;
    v_idx          INTEGER[] := ARRAY[]::INTEGER[];
    v_points       UUID[] := ARRAY[]::UUID[];
    v_delta        INTEGER[] := ARRAY[]::INTEGER[];
BEGIN
    IF p_from IS NULL OR p_to IS NULL OR p_to <= p_from THEN
        RAISE EXCEPTION 'p_from and p_to are required and p_to must be later than p_from'
            USING ERRCODE = '22023';
    END IF;
    IF p_to - p_from > c_max_window THEN
        RAISE EXCEPTION 'the 1-minute export read covers at most %', c_max_window
            USING ERRCODE = '22023';
    END IF;
    IF p_parameters IS NULL OR p_qualifiers IS NULL
       OR cardinality(p_parameters) <> cardinality(p_qualifiers)
       OR cardinality(p_parameters) > c_max_points THEN
        RAISE EXCEPTION 'p_parameters and p_qualifiers must be parallel arrays of at most % points', c_max_points
            USING ERRCODE = '22023';
    END IF;
    v_now := COALESCE(p_as_of, now());

    IF NOT admin.portal_user_can_access_site(p_portal_user_id, p_site_id) THEN
        RETURN;
    END IF;
    SELECT s.organization_id INTO v_org FROM metadata.sites AS s WHERE s.id = p_site_id;
    IF NOT EXISTS (
        SELECT 1
        FROM admin.list_accessible_assets(p_portal_user_id) AS la
        JOIN metadata.assets AS a ON a.id = la.asset_id
        WHERE la.asset_id = p_asset_id
          AND la.site_id = p_site_id
          AND a.site_id = p_site_id
          AND a.organization_id = v_org
          AND a.lifecycle_status = 'ACTIVE'
    ) THEN
        RETURN;
    END IF;

    -- 1-minute grid. Every site-local minute boundary is a UTC minute
    -- boundary (whole-minute offsets), so this is the Analytics 1m grid.
    v_grid_from := date_bin(c_minute, p_from, c_origin);
    v_grid_to   := date_bin(c_minute, p_to, c_origin);
    IF v_grid_to < p_to THEN
        v_grid_to := v_grid_to + c_minute;
    END IF;

    -- Points: the logical point of each (code, qualifier); register (delta)
    -- points have no 1-minute source (get_portal_asset_point_series raises
    -- for them at 1m) and are reported in the first row instead.
    FOR v_i IN 1 .. COALESCE(cardinality(p_parameters), 0) LOOP
        SELECT lp.id INTO v_point
        FROM metadata.logical_points AS lp
        JOIN config.parameters AS p ON p.id = lp.parameter_id
        WHERE p.code = p_parameters[v_i]
          AND lp.qualifier::TEXT IS NOT DISTINCT FROM p_qualifiers[v_i]
        ORDER BY lp.id
        LIMIT 1;
        CONTINUE WHEN v_point IS NULL;

        IF EXISTS (
            SELECT 1 FROM metadata.asset_points AS ap
            JOIN metadata.devices AS d ON d.id = ap.device_id
            JOIN config.energy_register_semantics AS ers
              ON ers.profile_id = d.profile_id AND ers.logical_point_id = ap.logical_point_id
             AND ers.is_active
            WHERE ap.asset_id = p_asset_id AND ap.logical_point_id = v_point
        ) THEN
            v_delta := v_delta || v_i;
        ELSE
            v_idx := v_idx || v_i;
            v_points := v_points || v_point;
        END IF;
    END LOOP;

    RETURN QUERY SELECT NULL::TIMESTAMPTZ, v_delta, NULL::DOUBLE PRECISION[];

    IF cardinality(v_idx) = 0 THEN
        RETURN;
    END IF;

    -- Capture-policy gating: get_portal_asset_point_series (migration 293).
    SELECT MIN(p.effective_from) INTO v_policy_from
    FROM config.telemetry_capture_policies AS p
    WHERE p.is_enabled AND (p.site_id = p_site_id OR p.site_id IS NULL);

    IF v_policy_from IS NOT NULL AND v_grid_to > v_policy_from THEN
        SELECT COUNT(DISTINCT b.capture_interval_seconds),
               MIN(b.capture_interval_seconds),
               bool_or(b.policy_id IS NULL)
        INTO v_capture_n, v_capture, v_policy_gap
        FROM (
            SELECT GREATEST(v_grid_from, v_policy_from) AS t
            UNION
            SELECT p.effective_from FROM config.telemetry_capture_policies AS p
            WHERE p.is_enabled AND (p.site_id = p_site_id OR p.site_id IS NULL)
              AND p.effective_from > GREATEST(v_grid_from, v_policy_from) AND p.effective_from < v_grid_to
            UNION
            SELECT p.effective_to FROM config.telemetry_capture_policies AS p
            WHERE p.is_enabled AND (p.site_id = p_site_id OR p.site_id IS NULL)
              AND p.effective_to IS NOT NULL
              AND p.effective_to > GREATEST(v_grid_from, v_policy_from) AND p.effective_to < v_grid_to
        ) AS candidates
        CROSS JOIN LATERAL telemetry.resolve_site_capture_bucket(p_site_id, candidates.t) AS b;

        IF v_policy_gap OR v_capture_n <> 1 OR v_capture <> 60 THEN
            RETURN;
        END IF;
    END IF;

    SELECT f.earliest_available INTO v_floor
    FROM analytics.get_analytics_point_resolution_floors(v_now) AS f
    WHERE f.source_kind = 'mean' AND f.resolution = '1m';
    IF v_floor IS NOT NULL AND v_grid_from < v_floor THEN
        RETURN;
    END IF;

    RETURN QUERY
    WITH points AS (
        SELECT u.idx, u.point
        FROM unnest(v_idx, v_points) AS u(idx, point)
    ),
    windows AS MATERIALIZED (
        SELECT pt.idx,
               ap.device_id AS w_device,
               ap.logical_point_id AS w_point,
               GREATEST(ap.effective_from, v_grid_from) AS w_from,
               LEAST(COALESCE(ap.effective_to, 'infinity'::TIMESTAMPTZ), v_grid_to) AS w_to,
               sc.scale AS w_scale,
               sc.value_offset AS w_offset
        FROM points AS pt
        JOIN metadata.asset_points AS ap
          ON ap.asset_id = p_asset_id AND ap.logical_point_id = pt.point
        CROSS JOIN LATERAL analytics.analytics_point_source_scale(ap.device_id, ap.logical_point_id) AS sc
        WHERE ap.effective_from < v_grid_to
          AND (ap.effective_to IS NULL OR ap.effective_to > v_grid_from)
    ),
    devices AS MATERIALIZED (
        SELECT w.w_device AS d_device,
               MIN(w.w_from) AS d_from,
               MAX(w.w_to) AS d_to,
               array_agg(DISTINCT w.w_point) AS d_points
        FROM windows AS w
        GROUP BY w.w_device
    ),
    -- One range scan per DEVICE on (device_id, event_time); the fence keeps
    -- the planner from flattening the probe into a join over every chunk
    -- (the migration 293 lesson).
    samples AS (
        SELECT w.idx,
               date_bin(c_minute, x.t, c_origin) AS s_bucket,
               CASE WHEN x.good THEN x.v * w.w_scale + w.w_offset END AS s_value
        FROM devices AS d
        CROSS JOIN LATERAL (
            SELECT np.logical_point_id AS point, np.event_time AS t, np.numeric_value AS v,
                   np.quality_code = 'GOOD' AS good
            FROM telemetry.normalized_points AS np
            WHERE np.device_id = d.d_device
              AND np.event_time >= d.d_from
              AND np.event_time < d.d_to
              AND np.logical_point_id = ANY (d.d_points)
              AND np.numeric_value IS NOT NULL
            OFFSET 0   -- planner fence (migration 312)
        ) AS x
        JOIN windows AS w
          ON w.w_device = d.d_device
         AND w.w_point = x.point
         AND x.t >= w.w_from
         AND x.t < w.w_to
    ),
    minute_values AS (
        SELECT s.s_bucket, s.idx, AVG(s.s_value)::DOUBLE PRECISION AS value
        FROM samples AS s
        GROUP BY s.s_bucket, s.idx
        HAVING COUNT(s.s_value) > 0
    )
    SELECT mv.s_bucket,
           array_agg(mv.idx ORDER BY mv.idx),
           array_agg(mv.value ORDER BY mv.idx)
    FROM minute_values AS mv
    GROUP BY mv.s_bucket
    ORDER BY mv.s_bucket;
END;
$function$;


ALTER FUNCTION analytics.get_portal_asset_measurements_1m(bigint, uuid, uuid, text[], text[], timestamptz, timestamptz, timestamptz) OWNER TO ems_admin;
REVOKE ALL ON FUNCTION analytics.get_portal_asset_measurements_1m(bigint, uuid, uuid, text[], text[], timestamptz, timestamptz, timestamptz) FROM PUBLIC;
GRANT EXECUTE ON FUNCTION analytics.get_portal_asset_measurements_1m(bigint, uuid, uuid, text[], text[], timestamptz, timestamptz, timestamptz) TO ems_app;


DO $post$
DECLARE
    v_sig CONSTANT TEXT := 'analytics.get_portal_asset_measurements_1m(bigint, uuid, uuid, text[], text[], timestamptz, timestamptz, timestamptz)';
BEGIN
    IF NOT EXISTS (
        SELECT 1 FROM pg_proc AS p JOIN pg_roles AS r ON r.oid = p.proowner
        WHERE p.oid = v_sig::regprocedure
          AND p.prosecdef AND p.provolatile = 's' AND r.rolname = 'ems_admin' AND p.proconfig IS NOT NULL
    ) THEN
        RAISE EXCEPTION 'Migration 336 postcondition failed: the read is not SECURITY DEFINER / STABLE / ems_admin / pinned search_path.';
    END IF;
    IF has_function_privilege('public', v_sig, 'EXECUTE')
       OR has_function_privilege('grafana_reader', v_sig, 'EXECUTE')
       OR has_function_privilege('ems_readonly', v_sig, 'EXECUTE')
       OR NOT has_function_privilege('ems_app', v_sig, 'EXECUTE') THEN
        RAISE EXCEPTION 'Migration 336 postcondition failed: unexpected EXECUTE grants.';
    END IF;
    RAISE NOTICE 'Migration 336: all postconditions passed (report measurement read present; SECURITY DEFINER, ems_app).';
END;
$post$;
