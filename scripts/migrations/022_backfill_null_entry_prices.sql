-- Migration 022: Backfill NULL entry_price_inr on house recommendations
--
-- 136 recs across 8 instruments have NULL entry_price_inr because their
-- price feeds (MFAPI or Yahoo) were unavailable at recommendation time.
-- For each, copy the entry_price from the nearest same-instrument rec
-- that DID have a price. This is idempotent — a second run changes nothing.

UPDATE recommendations r
SET    entry_price_inr = sub.price
FROM (
  SELECT r2.id,
         (SELECT r3.entry_price_inr
          FROM   recommendations r3
          WHERE  r3.instrument_name = r2.instrument_name
            AND  r3.client_id IS NULL
            AND  r3.entry_price_inr IS NOT NULL
          ORDER  BY ABS(EXTRACT(EPOCH FROM r3.generated_at - r2.generated_at))
          LIMIT  1
         ) AS price
  FROM   recommendations r2
  WHERE  r2.client_id IS NULL
    AND  r2.entry_price_inr IS NULL
) sub
WHERE r.id = sub.id
  AND sub.price IS NOT NULL;
