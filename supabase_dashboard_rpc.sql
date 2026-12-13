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


-- Comprehensive GROUP BY summary for FragDashboard & FragAdmin (seller, product, search, source)
CREATE OR REPLACE FUNCTION get_seller_analytics_summary(since_ts timestamptz DEFAULT NULL)
RETURNS jsonb
LANGUAGE sql
STABLE
AS $$
  WITH events AS (
    SELECT
      w.created_at,
      w.session_id,
      w.umbrella_title,
      w.liked_perfumes->0 AS e
    FROM wardrobe_logs w
    WHERE (since_ts IS NULL OR w.created_at >= since_ts)
      AND w.session_id IS NOT NULL
      AND w.session_id NOT IN ('anon', 'anon_session')
  ),
  totals AS (
    SELECT
      COUNT(*)::int AS total_events,
      COUNT(DISTINCT session_id)::int AS unique_sessions
    FROM events
  ),
  top_searches AS (
    SELECT
      lower(trim(e->>'query')) AS query,
      COUNT(*)::int AS count,
      COUNT(*) FILTER (WHERE COALESCE((e->>'results_count')::int, 0) = 0)::int AS zero_results
    FROM events
    WHERE umbrella_title = 'EVENT:search_query'
      AND NULLIF(trim(e->>'query'), '') IS NOT NULL
    GROUP BY 1
    ORDER BY count DESC
    LIMIT 50
  ),
  top_sellers AS (
    SELECT
      COALESCE(NULLIF(e->>'seller_name', ''), NULLIF(e->>'seller', ''), 'Unknown') AS seller,
      COUNT(*)::int AS clicks,
      COUNT(DISTINCT session_id)::int AS unique_shoppers
    FROM events
    WHERE umbrella_title IN ('EVENT:whatsapp_click', 'EVENT:seller_click', 'EVENT:decant_click')
    GROUP BY 1
    ORDER BY clicks DESC
    LIMIT 30
  ),
  top_perfumes AS (
    SELECT
      COALESCE(NULLIF(e->>'perfume_name', ''), NULLIF(e->>'fragrance_name', ''), NULLIF(e->>'name', ''), 'Unknown') AS perfume,
      COUNT(*)::int AS clicks
    FROM events
    WHERE umbrella_title IN ('EVENT:card_click', 'EVENT:whatsapp_click', 'EVENT:decant_click')
      AND COALESCE(NULLIF(e->>'perfume_name', ''), NULLIF(e->>'fragrance_name', ''), NULLIF(e->>'name', '')) IS NOT NULL
    GROUP BY 1
    ORDER BY clicks DESC
    LIMIT 50
  ),
  top_sources AS (
    SELECT
      COALESCE(NULLIF(e->>'source', ''), 'direct') AS source,
      COUNT(DISTINCT session_id)::int AS sessions,
      COUNT(*)::int AS events
    FROM events
    GROUP BY 1
    ORDER BY sessions DESC
    LIMIT 25
  )
  SELECT jsonb_build_object(
    'total_events', (SELECT total_events FROM totals),
    'unique_sessions', (SELECT unique_sessions FROM totals),
    'top_searches', COALESCE((SELECT jsonb_agg(row_to_json(top_searches)) FROM top_searches), '[]'::jsonb),
    'top_sellers', COALESCE((SELECT jsonb_agg(row_to_json(top_sellers)) FROM top_sellers), '[]'::jsonb),
    'top_perfumes', COALESCE((SELECT jsonb_agg(row_to_json(top_perfumes)) FROM top_perfumes), '[]'::jsonb),
    'top_sources', COALESCE((SELECT jsonb_agg(row_to_json(top_sources)) FROM top_sources), '[]'::jsonb)
  );
$$;
