BEGIN;

CREATE OR REPLACE VIEW public.owned_stocks AS
WITH disposal_totals AS (
    SELECT d.in_transaction_id, sum(d.disposed_shares) AS shares
    FROM public.disposals d
    GROUP BY d.in_transaction_id
), adjustment_totals AS (
    SELECT pa.transaction_id,
           sum(pa.adjustment) AS adjustment,
           sum(pa.adjustment * COALESCE(pa.exchange_rate, t.exchange_rate)) AS adjustment_base_currency
    FROM public.price_adjustments pa
    JOIN public.transactions t ON t.transaction_id = pa.transaction_id
    WHERE pa.date <= CURRENT_DATE
    GROUP BY pa.transaction_id
), remaining_shares AS (
    SELECT t.transaction_id,
           t.shares - COALESCE(d.shares, 0) AS shares,
           t.price - COALESCE(pa.adjustment, 0) AS price_adjusted,
           t.price * t.exchange_rate - COALESCE(pa.adjustment_base_currency, 0)
               AS price_adjusted_base_currency
    FROM public.transactions t
    LEFT JOIN disposal_totals d ON d.in_transaction_id = t.transaction_id
    LEFT JOIN adjustment_totals pa ON pa.transaction_id = t.transaction_id
    WHERE t.shares - COALESCE(d.shares, 0) <> 0
), owned_shares AS (
    SELECT t.portfolio_id,
           t.ticker,
           t.currency,
           sum(rs.shares) AS shares,
           sum(rs.shares * t.price * COALESCE(s.leverage, 1)) AS expenditure,
           sum(rs.shares * t.price * t.exchange_rate * COALESCE(s.leverage, 1))
               AS expenditure_base_currency,
           sum(rs.shares * t.price) / sum(rs.shares) AS average_price,
           sum(rs.shares * t.price * t.exchange_rate) / sum(rs.shares) AS average_price_base_currency,
           public.first(t.price, 1 ORDER BY t.date DESC, t.transaction_id DESC) AS last_purchase_price,
           sum(rs.shares * rs.price_adjusted) / sum(rs.shares) AS average_price_adjusted,
           sum(rs.shares * rs.price_adjusted * COALESCE(s.leverage, 1)) AS expenditure_adjusted,
           sum(rs.shares * rs.price_adjusted_base_currency) / sum(rs.shares)
               AS average_price_adjusted_base_currency,
           sum(rs.shares * rs.price_adjusted_base_currency * COALESCE(s.leverage, 1))
               AS expenditure_adjusted_base_currency
    FROM public.transactions t
    JOIN remaining_shares rs ON rs.transaction_id = t.transaction_id
    LEFT JOIN public.securities s ON s.ticker = t.ticker
    GROUP BY t.portfolio_id, t.ticker, t.currency
)
SELECT p.portfolio_id,
       p.name AS portfolio_name,
       os.ticker,
       s.short_name,
       s.market,
       os.shares,
       q.close AS last_price,
       os.currency,
       CASE WHEN os.currency = p.currency THEN 1 ELSE e.close END AS exchange_rate,
       q.close * CASE WHEN os.currency = p.currency THEN 1 ELSE e.close END AS last_price_base_currency,
       round(os.average_price, 2) AS average_price,
       round(os.average_price_base_currency, 2) AS average_price_base_currency,
       COALESCE(s.leverage, 1) AS leverage,
       round(os.shares * COALESCE(q.close, os.last_purchase_price[1]) * COALESCE(s.leverage, 1)
             - os.expenditure, 2) AS gain,
       round((os.shares * COALESCE(q.close, os.last_purchase_price[1]) * COALESCE(s.leverage, 1)
              - os.expenditure) / abs(os.expenditure) * 100, 2) AS percentage_gain,
       round(os.shares * COALESCE(q.close, os.last_purchase_price[1]) * COALESCE(s.leverage, 1)
             * CASE WHEN os.currency = p.currency THEN 1 ELSE e.close END
             - os.expenditure_base_currency, 2) AS gain_base_currency,
       round((os.shares * COALESCE(q.close, os.last_purchase_price[1]) * COALESCE(s.leverage, 1)
              * CASE WHEN os.currency = p.currency THEN 1 ELSE e.close END
              - os.expenditure_base_currency) / abs(os.expenditure_base_currency) * 100, 2)
           AS percentage_gain_base_currency,
       round(os.shares * COALESCE(q.close, os.last_purchase_price[1]) * COALESCE(s.leverage, 1), 2)
           AS market_value,
       round(os.shares * COALESCE(q.close, os.last_purchase_price[1]) * COALESCE(s.leverage, 1)
             * CASE WHEN os.currency = p.currency THEN 1 ELSE e.close END, 2) AS market_value_base_currency,
       round(os.expenditure_base_currency, 2) AS investment_base_currency,
       round(os.average_price_adjusted, 2) AS average_price_adjusted,
       round(os.shares * COALESCE(q.close, os.last_purchase_price[1]) * COALESCE(s.leverage, 1)
             - os.expenditure_adjusted, 2) AS gain_adjusted,
       round((os.shares * COALESCE(q.close, os.last_purchase_price[1]) * COALESCE(s.leverage, 1)
              - os.expenditure_adjusted) / NULLIF(abs(os.expenditure_adjusted), 0) * 100, 2)
           AS percentage_gain_adjusted,
       round(os.shares * COALESCE(q.close, os.last_purchase_price[1]) * COALESCE(s.leverage, 1)
             * CASE WHEN os.currency = p.currency THEN 1 ELSE e.close END
             - os.expenditure_adjusted_base_currency, 2) AS gain_adjusted_base_currency,
       round((os.shares * COALESCE(q.close, os.last_purchase_price[1]) * COALESCE(s.leverage, 1)
              * CASE WHEN os.currency = p.currency THEN 1 ELSE e.close END
              - os.expenditure_adjusted_base_currency) / NULLIF(abs(os.expenditure_adjusted_base_currency), 0) * 100, 2)
           AS percentage_gain_adjusted_base_currency
FROM owned_shares os
JOIN public.portfolios p ON p.portfolio_id = os.portfolio_id
LEFT JOIN public.securities s ON s.ticker = os.ticker
LEFT JOIN public.latest_quotes q ON q.ticker = os.ticker
LEFT JOIN public.latest_quotes e ON e.ticker::text = os.currency::text || p.currency::text
    AND os.currency <> p.currency
ORDER BY p.portfolio_id;

COMMIT;
