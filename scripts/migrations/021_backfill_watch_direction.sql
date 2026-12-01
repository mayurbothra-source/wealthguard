-- 021: backfill direction_correct for WATCH outcomes
--
-- Purpose
--   The trackRecordEngine now scores WATCH predictions: right if the return
--   stayed within ±3%, wrong if the price moved more. Previously WATCH rows
--   had direction_correct = NULL (unscored).
--
--   This migration backfills existing WATCH outcomes so the stored verdicts
--   are correct immediately, without waiting for the next engine run.
--
--   Rules (matching trackRecordEngine.isDirectionCorrect):
--     - return rounds to 0.00% (abs < 0.005) → NULL (inconclusive, same as
--       directional signals with a flat price)
--     - abs(return) <= 3.0 → TRUE  (price held, WATCH was right)
--     - abs(return) > 3.0  → FALSE (price moved, WATCH missed it)
--
--   Also re-rolls recommendations.outcome_correct using the 14-Day horizon
--   checkpoint (the new rollupOutcome logic) instead of the old pessimistic
--   "any false → all false" rule.
--
-- Run after 020. Idempotent.

BEGIN;

-- Step 1: Score WATCH outcomes that have a measurable return but no verdict yet.
-- Uses the checkpoint's own return field based on its label.
UPDATE recommendation_outcomes o
SET direction_correct = CASE
  WHEN r.action = 'WATCH' AND o.outcome_status = 'measured' THEN
    CASE
      WHEN o.checkpoint_label = 'Weekly'    AND o.return_1w_pct IS NOT NULL THEN
        CASE WHEN ABS(o.return_1w_pct) < 0.005 THEN NULL
             WHEN ABS(o.return_1w_pct) <= 3.0 THEN TRUE
             ELSE FALSE END
      WHEN o.checkpoint_label = '14-Day'    AND o.return_14d_pct IS NOT NULL THEN
        CASE WHEN ABS(o.return_14d_pct) < 0.005 THEN NULL
             WHEN ABS(o.return_14d_pct) <= 3.0 THEN TRUE
             ELSE FALSE END
      WHEN o.checkpoint_label = 'Monthly'   AND o.return_1m_pct IS NOT NULL THEN
        CASE WHEN ABS(o.return_1m_pct) < 0.005 THEN NULL
             WHEN ABS(o.return_1m_pct) <= 3.0 THEN TRUE
             ELSE FALSE END
      WHEN o.checkpoint_label = 'Quarterly' AND o.return_3m_pct IS NOT NULL THEN
        CASE WHEN ABS(o.return_3m_pct) < 0.005 THEN NULL
             WHEN ABS(o.return_3m_pct) <= 3.0 THEN TRUE
             ELSE FALSE END
      WHEN o.checkpoint_label = 'Annual'    AND o.return_1y_pct IS NOT NULL THEN
        CASE WHEN ABS(o.return_1y_pct) < 0.005 THEN NULL
             WHEN ABS(o.return_1y_pct) <= 3.0 THEN TRUE
             ELSE FALSE END
      ELSE NULL
    END
  ELSE o.direction_correct  -- leave non-WATCH rows unchanged
END
FROM recommendations r
WHERE o.recommendation_id = r.id
  AND r.action = 'WATCH'
  AND o.direction_correct IS NULL
  AND o.outcome_status = 'measured';

-- Step 2: Re-roll recommendations.outcome_correct using the 14-Day horizon
-- checkpoint as the authoritative verdict, falling back to Weekly.
-- This replaces the old "any false → all false" pessimistic rollup.
WITH horizon_verdict AS (
  SELECT
    o.recommendation_id,
    -- Pick the first available horizon: 14-Day > Weekly > Monthly > Quarterly
    (ARRAY_AGG(o.direction_correct ORDER BY
      CASE o.checkpoint_label
        WHEN '14-Day'    THEN 1
        WHEN 'Weekly'    THEN 2
        WHEN 'Monthly'   THEN 3
        WHEN 'Quarterly' THEN 4
        ELSE 5
      END
    ) FILTER (WHERE o.direction_correct IS NOT NULL))[1] AS verdict
  FROM recommendation_outcomes o
  WHERE o.client_id IS NULL  -- house recommendations only
  GROUP BY o.recommendation_id
)
UPDATE recommendations r
SET outcome_correct = hv.verdict
FROM horizon_verdict hv
WHERE r.id = hv.recommendation_id
  AND r.client_id IS NULL
  AND (r.outcome_correct IS DISTINCT FROM hv.verdict);

COMMIT;
