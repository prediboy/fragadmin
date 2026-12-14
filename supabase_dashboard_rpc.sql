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
  top_decants AS (
    SELECT
      COALESCE(NULLIF(e->>'name', ''), NULLIF(e->>'perfume_name', ''), NULLIF(e->>'fragrance_name', ''), 'Unknown') AS perfume,
      COUNT(*)::int AS clicks,
      COALESCE(SUM(CASE WHEN (e->>'price') ~ '^[0-9]+(\.[0-9]+)?$' THEN (e->>'price')::numeric ELSE 0 END), 0)::numeric AS gmv
    FROM events
    WHERE (umbrella_title = 'EVENT:decant_click' OR (umbrella_title IN ('EVENT:whatsapp_click', 'EVENT:seller_click') AND COALESCE(e->>'format', e->>'type', '') = 'decant'))
    GROUP BY 1
    ORDER BY clicks DESC
    LIMIT 30
  ),
  top_filters AS (
    SELECT
      COALESCE(NULLIF(e->>'summary', ''), 'Filter') AS name,
      'Catalog' AS category,
      COUNT(*)::int AS count,
      COUNT(DISTINCT session_id)::int AS unique_shoppers,
      ROUND(AVG(COALESCE((e->>'results_count')::numeric, 0)))::int AS avg_matches
    FROM events
    WHERE umbrella_title = 'EVENT:filter_applied'
    GROUP BY 1
    ORDER BY count DESC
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
    'top_decants', COALESCE((SELECT jsonb_agg(row_to_json(top_decants)) FROM top_decants), '[]'::jsonb),
    'top_filters', COALESCE((SELECT jsonb_agg(row_to_json(top_filters)) FROM top_filters), '[]'::jsonb),
    'top_sources', COALESCE((SELECT jsonb_agg(row_to_json(top_sources)) FROM top_sources), '[]'::jsonb)
  );
$$;


-- Full server-side GROUP BY RPC for FragAdmin (replaces 6.6-8.1 MB raw wardrobe_logs downloads with ~15 KB)
CREATE OR REPLACE FUNCTION get_fragadmin_analytics(since_ts timestamptz DEFAULT NULL)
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
      COUNT(DISTINCT session_id)::int AS unique_sessions,
      COUNT(*) FILTER (WHERE umbrella_title = 'EVENT:search_query')::int AS total_searches,
      COUNT(*) FILTER (WHERE umbrella_title = 'EVENT:search_query' AND COALESCE((e->>'results_count')::int, 0) = 0)::int AS zero_results,
      COUNT(*) FILTER (WHERE umbrella_title = 'EVENT:card_click')::int AS total_card_clicks,
      COUNT(*) FILTER (WHERE umbrella_title IN ('EVENT:whatsapp_click', 'EVENT:seller_click', 'EVENT:decant_click'))::int AS total_whatsapp_clicks,
      COUNT(*) FILTER (WHERE umbrella_title IN ('EVENT:whatsapp_click', 'EVENT:seller_click') AND COALESCE(e->>'format', e->>'type', 'bottle') <> 'decant')::int AS bottle_clicks,
      COUNT(*) FILTER (WHERE umbrella_title = 'EVENT:decant_click' OR (umbrella_title IN ('EVENT:whatsapp_click', 'EVENT:seller_click') AND COALESCE(e->>'format', e->>'type', '') = 'decant'))::int AS decant_clicks,
      COALESCE(SUM(CASE WHEN umbrella_title IN ('EVENT:whatsapp_click', 'EVENT:seller_click', 'EVENT:decant_click') AND (e->>'price') ~ '^[0-9]+(\.[0-9]+)?$' THEN (e->>'price')::numeric ELSE 0 END), 0)::numeric AS inquired_pipeline,
      COALESCE(SUM(CASE WHEN umbrella_title IN ('EVENT:whatsapp_click', 'EVENT:seller_click') AND COALESCE(e->>'format', e->>'type', 'bottle') <> 'decant' AND (e->>'price') ~ '^[0-9]+(\.[0-9]+)?$' THEN (e->>'price')::numeric ELSE 0 END), 0)::numeric AS bottle_gmv,
      COALESCE(SUM(CASE WHEN (umbrella_title = 'EVENT:decant_click' OR (umbrella_title IN ('EVENT:whatsapp_click', 'EVENT:seller_click') AND COALESCE(e->>'format', e->>'type', '') = 'decant')) AND (e->>'price') ~ '^[0-9]+(\.[0-9]+)?$' THEN (e->>'price')::numeric ELSE 0 END), 0)::numeric AS decant_gmv,
      COUNT(*) FILTER (WHERE umbrella_title = 'EVENT:filter_applied')::int AS filter_events,
      COUNT(DISTINCT session_id) FILTER (WHERE umbrella_title = 'EVENT:filter_applied')::int AS filter_sessions
    FROM events
  ),
  seller_conversions AS (
    SELECT
      COALESCE(NULLIF(e->>'seller_name', ''), NULLIF(e->>'seller', ''), 'Unknown') AS seller,
      COUNT(*)::int AS clicks,
      COUNT(DISTINCT session_id)::int AS unique_shoppers,
      COUNT(*) FILTER (WHERE umbrella_title IN ('EVENT:whatsapp_click', 'EVENT:seller_click') AND COALESCE(e->>'format', e->>'type', 'bottle') <> 'decant')::int AS bottle_clicks,
      COUNT(*) FILTER (WHERE umbrella_title = 'EVENT:decant_click' OR (umbrella_title IN ('EVENT:whatsapp_click', 'EVENT:seller_click') AND COALESCE(e->>'format', e->>'type', '') = 'decant'))::int AS decant_clicks,
      COALESCE(SUM(CASE WHEN (e->>'price') ~ '^[0-9]+(\.[0-9]+)?$' THEN (e->>'price')::numeric ELSE 0 END), 0)::numeric AS pipeline_value
    FROM events
    WHERE umbrella_title IN ('EVENT:whatsapp_click', 'EVENT:seller_click', 'EVENT:decant_click')
    GROUP BY 1
    ORDER BY clicks DESC
    LIMIT 30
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
  top_decants AS (
    SELECT
      COALESCE(NULLIF(e->>'name', ''), NULLIF(e->>'perfume_name', ''), NULLIF(e->>'fragrance_name', ''), 'Unknown') AS perfume,
      COUNT(*)::int AS clicks,
      COALESCE(SUM(CASE WHEN (e->>'price') ~ '^[0-9]+(\.[0-9]+)?$' THEN (e->>'price')::numeric ELSE 0 END), 0)::numeric AS gmv
    FROM events
    WHERE (umbrella_title = 'EVENT:decant_click' OR (umbrella_title IN ('EVENT:whatsapp_click', 'EVENT:seller_click') AND COALESCE(e->>'format', e->>'type', '') = 'decant'))
    GROUP BY 1
    ORDER BY clicks DESC
    LIMIT 30
  ),
  top_filters AS (
    SELECT
      COALESCE(NULLIF(e->>'summary', ''), 'Filter') AS name,
      'Catalog' AS category,
      COUNT(*)::int AS count,
      COUNT(DISTINCT session_id)::int AS unique_shoppers,
      ROUND(AVG(COALESCE((e->>'results_count')::numeric, 0)))::int AS avg_matches
    FROM events
    WHERE umbrella_title = 'EVENT:filter_applied'
    GROUP BY 1
    ORDER BY count DESC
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
  ),
  daily AS (
    SELECT
      to_char(created_at AT TIME ZONE 'UTC', 'YYYY-MM-DD') AS day,
      COUNT(*)::int AS events,
      COUNT(DISTINCT session_id)::int AS sessions,
      COUNT(*) FILTER (WHERE umbrella_title IN ('EVENT:whatsapp_click', 'EVENT:seller_click', 'EVENT:decant_click'))::int AS leads,
      COALESCE(SUM(CASE WHEN umbrella_title IN ('EVENT:whatsapp_click', 'EVENT:seller_click', 'EVENT:decant_click') AND (e->>'price') ~ '^[0-9]+(\.[0-9]+)?$' THEN (e->>'price')::numeric ELSE 0 END), 0)::numeric AS gmv
    FROM events
    GROUP BY 1
    ORDER BY day DESC
    LIMIT 90
  )
  SELECT jsonb_build_object(
    'totals', (SELECT row_to_json(totals) FROM totals),
    'seller_conversions', COALESCE((SELECT jsonb_agg(row_to_json(seller_conversions)) FROM seller_conversions), '[]'::jsonb),
    'top_searches', COALESCE((SELECT jsonb_agg(row_to_json(top_searches)) FROM top_searches), '[]'::jsonb),
    'top_perfumes', COALESCE((SELECT jsonb_agg(row_to_json(top_perfumes)) FROM top_perfumes), '[]'::jsonb),
    'top_decants', COALESCE((SELECT jsonb_agg(row_to_json(top_decants)) FROM top_decants), '[]'::jsonb),
    'top_filters', COALESCE((SELECT jsonb_agg(row_to_json(top_filters)) FROM top_filters), '[]'::jsonb),
    'top_sources', COALESCE((SELECT jsonb_agg(row_to_json(top_sources)) FROM top_sources), '[]'::jsonb),
    'daily', COALESCE((SELECT jsonb_agg(row_to_json(daily)) FROM daily), '[]'::jsonb)
  );
$$;
