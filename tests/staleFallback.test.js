/**
 * Stale-cache fallback: when Yahoo returns 429 on the fresh fetch but a
 * previous successful run cached real price history, the scoring engine uses
 * the stale cache instead of marking the instrument as insufficient_data.
 *
 * No network: axios and supabase are both mocked.
 */
process.env.NODE_ENV = 'test';
const ck = require('./_check');
const Module = require('module'), orig = Module._load;
const makeDb = require('./_fakeDb');
const fakeDb = makeDb();

// Pre-seed the instrument_fundamentals cache with a "stale" row that has
// real price history from a previous successful run (refreshed_at is old).
const STALE_PRICE_STATS = {
  data_points: 245,
  last_close: 2450,
  volatility_pct: 18.5,
  sharpe: 0.72,
  max_drawdown_pct: -12.3,
  rsi_14: 55,
  ma_50: 2400,
  ma_200: 2300,
  above_ma_50: true,
  above_ma_200: true,
  golden_cross: true,
  return_1m: 2.1,
  return_3m: 5.4,
  return_6m: 10.2,
  return_1y: 15.8,
  pct_from_52w_high: -3.2,
  pct_above_52w_low: 22.1,
};
const STALE_FUNDAMENTALS = {
  trailing_pe: 22.5,
  forward_pe: 18.0,
  price_to_book: 3.2,
  return_on_equity: 0.18,
  debt_to_equity: 45.2,
};

fakeDb.seed('instrument_fundamentals', [{
  symbol: 'RELIANCE.NS',
  category: 'large_cap_equity',
  price_stats: STALE_PRICE_STATS,
  fundamentals: STALE_FUNDAMENTALS,
  price_reason: null,
  fundamentals_reason: null,
  refreshed_at: new Date(Date.now() - 48 * 3600000).toISOString(), // 48 hours old
}]);

// Mock axios to always return 429 (simulating rate limiting)
Module._load = function (r, p, i) {
  if (r === 'axios') return {
    get: async () => {
      throw Object.assign(new Error('http'), { response: { status: 429 } });
    },
  };
  if (r.includes('config/supabase')) return { supabaseAdmin: fakeDb, supabase: fakeDb };
  if (r === './marketData' || r.endsWith('/marketData')) {
    return { getMFNavHistory: async () => ({ closes: null, reason: 'MFAPI returned no NAV' }) };
  }
  return orig(r, p, i);
};

const fp = require('../backend/services/fundamentalsProvider');

(async () => {
  console.log('\n── stale-cache fallback in buildMetrics ──');

  const instruments = [
    { symbol: 'RELIANCE.NS', yahoo_ticker: 'RELIANCE.NS', category: 'large_cap_equity', price_source: 'yahoo' },
  ];

  const { metrics, summary } = await fp.buildMetrics(instruments);
  const m = metrics['RELIANCE.NS'];

  ck('stale fallback produced price_stats with data_points',
    m && m.price_stats && m.price_stats.data_points === 245);
  ck('price_reason mentions stale cache fallback',
    m && m.price_reason && m.price_reason.startsWith('stale cache fallback'));
  ck('price_reason contains the original 429 error',
    m && m.price_reason && m.price_reason.includes('HTTP 429'));
  ck('fundamentals also fell back to stale cache',
    m && m.fundamentals && m.fundamentals.trailing_pe === 22.5);
  ck('refreshed_at was NOT updated (so next run retries)',
    m && new Date(m.refreshed_at).getTime() < Date.now() - 40 * 3600000);
  ck('summary counts the stale fallback',
    summary.stale_fallback >= 1);
  ck('summary counts this instrument as having price history',
    summary.with_price_history === 1 && summary.no_price_feed === 0);

  // Verify the lever engine treats this as sufficient data
  const leverEngine = require('../backend/services/leverEngine');
  const macroData = { vix: 15, nifty_pe: 22, india_gdp_growth: 6.5, india_cpi: 4.8, usd_inr: 84 };
  const scores = leverEngine.scoreInstrument(instruments[0], macroData, m);
  ck('sufficient_data is true (stale cache has 245 data points >= 25)',
    scores._audit.insufficient_data === false);
  ck('composite is a real score (not forced to WATCH)',
    scores.composite > 0);

  const decision = leverEngine.decideAction({
    composite: scores.composite,
    insufficient_data: scores._audit.insufficient_data,
    price_source: 'yahoo',
  });
  ck('decideAction respects the composite (not forced WATCH by no-data rule)',
    decision.reason === null);
})();
