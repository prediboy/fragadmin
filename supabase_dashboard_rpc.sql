-- Run this in Supabase SQL Editor to enable server-side GROUP BY aggregations
-- for FragDashboard and FragAdmin (reduces 8.14 MB raw log downloads to ~10 KB).

CREATE OR REPLACE FUNCTION get_wardrobe_dashboard_stats(since_ts timestamptz DEFAULT NULL)
RETURNS jsonb
LANGUAGE sql
STABLE
AS $$
  WITH filtered AS (
    SELECT created_at, session_id, umbrella_title, umbrella_season
    FROM wardrobe_logs
    WHERE (since_ts IS NULL OR created_at >= since_ts)
  ),
  totals AS (
    SELECT
      COUNT(*)::int AS total_events,
      COUNT(DISTINCT session_id)::int AS unique_sessions
    FROM filtered
  ),
  by_title AS (
    SELECT COALESCE(umbrella_title, 'unknown') AS title, COUNT(*)::int AS count
    FROM filtered
    GROUP BY 1
    ORDER BY count DESC
    LIMIT 100
  ),
  by_season AS (
    SELECT COALESCE(umbrella_season, 'unknown') AS season, COUNT(*)::int AS count
    FROM filtered
    GROUP BY 1
    ORDER BY count DESC
    LIMIT 50
  ),
  daily AS (
    SELECT
      to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD') AS day,
      COUNT(*)::int AS events,
      COUNT(DISTINCT session_id)::int AS sessions
    FROM filtered
    GROUP BY 1
    ORDER BY day DESC
    LIMIT 90
  )
  SELECT jsonb_build_object(
    'total_events', (SELECT total_events FROM totals),
    'unique_sessions', (SELECT unique_sessions FROM totals),
    'by_title', COALESCE((SELECT jsonb_agg(row_to_json(by_title)) FROM by_title), '[]'::jsonb),
    'by_season', COALESCE((SELECT jsonb_agg(row_to_json(by_season)) FROM by_season), '[]'::jsonb),
    'daily', COALESCE((SELECT jsonb_agg(row_to_json(daily)) FROM daily), '[]'::jsonb)
  );
$$;
