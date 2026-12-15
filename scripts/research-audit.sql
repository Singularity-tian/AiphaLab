-- Run as a single read-only query against the Personal CIO schema.
-- psql -X -v ON_ERROR_STOP=1 -f scripts/research-audit.sql
-- Supply the connection through your usual PG service. Do not commit the result.
-- Returns counts and research identifiers only. No portfolio, prompt or order data.
-- An old ready proposal is a review candidate. Its thesis may still be valid.
WITH ready AS (
  -- Until structured horizons exist, treat only the explicit 2–8 week
  -- label as eight elapsed weeks (1,344 hours) from proposal creation.
  SELECT p.created_at,
         p.horizon ~* '^ *2[-–]8 +weeks *$' AS known_window,
         r.data_snapshot_json #>> '{earnings,date}' AS expected_date
  FROM trade_proposals p
  LEFT JOIN research_reports r ON r.id = p.research_report_id
  WHERE p.mode = 'personal_desk' AND p.status = 'ready'
), completed AS (
  SELECT id, ticker, created_at,
         report_md ILIKE '%## What Would Change My Mind%' AS has_review_section,
         data_snapshot_json IS NOT NULL AS has_snapshot,
         data_snapshot_json -> 'statements' AS fs
  FROM research_reports
  WHERE status = 'complete'
), pairs AS (
  SELECT id, created_at, fs,
         lag(id) OVER w AS prior_id, lag(fs) OVER w AS prior_fs,
         lag(created_at) OVER w AS prior_at
  FROM completed
  WINDOW w AS (PARTITION BY ticker ORDER BY created_at, id)
), comparable AS (
  -- Same labels are a reason to reconcile values, not proof of matching
  -- currency, filing, accounting basis, publication time or revision.
  SELECT * FROM pairs
  WHERE NULLIF(fs->>'period', '') = prior_fs->>'period'
    AND NULLIF(fs->>'fiscalYear', '') = prior_fs->>'fiscalYear'
), changed AS (
  SELECT c.id, c.prior_id, s.section || '.' || f.key AS metric
  FROM comparable c
  CROSS JOIN (VALUES ('income'), ('balance'), ('cashflow')) s(section)
  CROSS JOIN LATERAL jsonb_each(
    CASE WHEN jsonb_typeof(c.fs->s.section) = 'object'
         THEN c.fs->s.section ELSE '{}'::jsonb END
  ) f
  WHERE jsonb_typeof(f.value) = 'number'
    AND jsonb_typeof(c.prior_fs->s.section->f.key) = 'number'
    AND f.value <> c.prior_fs->s.section->f.key
)
SELECT now() AS checked_at,
  (SELECT count(*) FROM research_reports) AS report_rows,
  (SELECT count(*) FROM research_reports WHERE status = 'failed') AS failed_reports,
  (SELECT count(*) FROM completed) AS completed_reports,
  (SELECT count(DISTINCT ticker) FROM completed) AS researched_tickers,
  (SELECT count(*) FROM completed WHERE has_snapshot) AS saved_snapshots,
  (SELECT count(*) FROM completed WHERE has_review_section) AS labeled_review_sections,
  (SELECT max(created_at) FROM completed) AS latest_complete_request,
  (SELECT count(*) FROM investment_theses WHERE mode = 'personal_desk' AND status = 'active') AS active_theses,
  (SELECT count(*) FROM trade_proposals WHERE mode = 'personal_desk') AS proposals,
  (SELECT count(*) FROM ready) AS ready,
  (SELECT count(*) FROM ready WHERE known_window AND created_at + interval '1344 hours' < now()) AS ready_past_eight_weeks,
  (SELECT count(*) FROM ready WHERE NOT known_window) AS ready_with_other_horizon,
  -- Scheduled dates are hints only. They do not establish that a filing arrived.
  (SELECT count(*) FROM ready WHERE expected_date ~ '^[0-9]{4}-[0-9]{2}-[0-9]{2}$'
    AND expected_date < to_char(now() AT TIME ZONE 'UTC', 'YYYY-MM-DD')) AS ready_past_expected_date,
  (SELECT count(*) FROM proposal_decisions d JOIN trade_proposals p ON p.id = d.proposal_id
     WHERE p.mode = 'personal_desk') AS decision_events,
  (SELECT count(*) FROM manual_fills f JOIN trade_proposals p ON p.id = f.proposal_id
     WHERE p.mode = 'personal_desk') AS manual_fill_records,
  (SELECT count(*) FROM proposal_postmortems m JOIN trade_proposals p ON p.id = m.proposal_id
     WHERE p.mode = 'personal_desk') AS postmortems,
  (SELECT count(*) FROM pairs WHERE prior_id IS NOT NULL) AS adjacent_pairs,
  (SELECT count(*) FROM pairs WHERE (created_at AT TIME ZONE 'UTC')::date >
       (prior_at AT TIME ZONE 'UTC')::date) AS cross_day_pairs,
  (SELECT count(*) FROM comparable) AS same_period_pairs,
  (SELECT coalesce(jsonb_agg(jsonb_build_object('from', prior_id, 'to', id, 'field', metric)
     ORDER BY prior_id, id, metric), '[]'::jsonb) FROM changed) AS fields_to_reconcile;
