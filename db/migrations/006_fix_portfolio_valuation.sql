BEGIN;

CREATE OR REPLACE VIEW public.portfolios_ext AS
WITH cache AS (
    SELECT o.portfolio_id,
           sum(CASE WHEN o.type = 'withdraw' THEN -o.value ELSE o.value END) AS value,
           sum(o.commision) AS commision
    FROM public.operations o
    GROUP BY o.portfolio_id
), dividend AS (
    SELECT o.portfolio_id, sum(o.value) AS value,
           sum(o.commision) AS commision, sum(o.tax) AS tax
    FROM public.operations o
    WHERE o.type = 'dividend'
    GROUP BY o.portfolio_id
), bondinterest AS (
    SELECT o.portfolio_id, sum(o.value) AS value,
           sum(o.commision) AS commision, sum(o.tax) AS tax
    FROM public.operations o
    WHERE o.type = 'bond interest'
    GROUP BY o.portfolio_id
), expenditure AS (
    SELECT t.portfolio_id,
           sum(t.shares * t.price * t.exchange_rate * COALESCE(s.leverage, 1)) AS value,
           sum(t.commision) AS commision, sum(t.tax) AS tax
    FROM public.transactions t
    LEFT JOIN public.securities s ON s.ticker = t.ticker
    GROUP BY t.portfolio_id
), gain_of_sold_shares AS (
    SELECT tin.portfolio_id,
           sum(d.disposed_shares * tout.price * tout.exchange_rate * COALESCE(s.leverage, 1)
               - d.disposed_shares * tin.price * tin.exchange_rate * COALESCE(s.leverage, 1)) AS value
    FROM public.disposals d
    JOIN public.transactions tin ON tin.transaction_id = d.in_transaction_id
    JOIN public.transactions tout ON tout.transaction_id = d.out_transaction_id
    LEFT JOIN public.securities s ON s.ticker = tin.ticker
    WHERE d.disposed
    GROUP BY tin.portfolio_id
), owned_shares_summary AS (
    SELECT s.portfolio_id,
           sum(s.gain_base_currency) AS gain_of_owned_shares,
           sum(s.market_value_base_currency) AS market_value_base_currency
    FROM public.owned_stocks s
    GROUP BY s.portfolio_id
), annual_balance AS (
    WITH annual_disposals AS (
        SELECT d.in_transaction_id, d.out_transaction_id, d.disposed_shares, d.disposed
        FROM public.disposals d
        JOIN public.transactions tout ON d.out_transaction_id = tout.transaction_id
        JOIN public.annual_range ar
            ON ar.range @> tout.date AND ar.year = extract(year FROM current_date)::smallint
    ), annual_transactions AS (
        SELECT in_transaction_id AS transaction_id FROM annual_disposals
        UNION
        SELECT out_transaction_id AS transaction_id FROM annual_disposals
    ), annual_costs AS (
        SELECT t.portfolio_id, sum(t.commision) AS commision, sum(t.tax) AS tax
        FROM public.transactions t
        JOIN annual_transactions at ON at.transaction_id = t.transaction_id
        GROUP BY t.portfolio_id
    ), annual_revenue AS (
        SELECT tin.portfolio_id,
               sum(d.disposed_shares * tin.price * tin.exchange_rate * COALESCE(s.leverage, 1)) AS outcome,
               sum(d.disposed_shares * tout.price * tout.exchange_rate * COALESCE(s.leverage, 1)) AS income
        FROM annual_disposals d
        JOIN public.transactions tout ON tout.transaction_id = d.out_transaction_id
        JOIN public.transactions tin ON tin.transaction_id = d.in_transaction_id
        LEFT JOIN public.securities s ON s.ticker = tin.ticker
        WHERE d.disposed
        GROUP BY tin.portfolio_id
    )
    SELECT ar.portfolio_id, ar.outcome + ac.tax + ac.commision AS outcome, ar.income
    FROM annual_revenue ar
    JOIN annual_costs ac ON ac.portfolio_id = ar.portfolio_id
), month_balance AS (
    WITH month_disposals AS (
        SELECT d.in_transaction_id, d.out_transaction_id, d.disposed_shares, d.disposed
        FROM public.disposals d
        JOIN public.transactions tout ON d.out_transaction_id = tout.transaction_id
            AND extract(year FROM tout.date) = extract(year FROM current_date)
            AND extract(month FROM tout.date) = extract(month FROM current_date)
    ), month_transactions AS (
        SELECT in_transaction_id AS transaction_id FROM month_disposals
        UNION
        SELECT out_transaction_id AS transaction_id FROM month_disposals
    ), month_costs AS (
        SELECT t.portfolio_id, sum(t.commision) AS commision, sum(t.tax) AS tax
        FROM public.transactions t
        JOIN month_transactions mt ON mt.transaction_id = t.transaction_id
        GROUP BY t.portfolio_id
    ), month_revenue AS (
        SELECT tin.portfolio_id,
               sum(d.disposed_shares * tin.price * tin.exchange_rate * COALESCE(s.leverage, 1)) AS outcome,
               sum(d.disposed_shares * tout.price * tout.exchange_rate * COALESCE(s.leverage, 1)) AS income
        FROM month_disposals d
        JOIN public.transactions tout ON tout.transaction_id = d.out_transaction_id
        JOIN public.transactions tin ON tin.transaction_id = d.in_transaction_id
        LEFT JOIN public.securities s ON s.ticker = tin.ticker
        WHERE d.disposed
        GROUP BY tin.portfolio_id
    )
    SELECT mr.portfolio_id, mr.outcome + mc.tax + mc.commision AS outcome, mr.income
    FROM month_revenue mr
    JOIN month_costs mc ON mc.portfolio_id = mr.portfolio_id
)
SELECT p.portfolio_id,
       p.name,
       p.currency,
       cb.value AS cache_value,
       round(gss.value, 2) AS gain_of_sold_shares,
       e.commision,
       e.tax,
       round(oss.gain_of_owned_shares, 2) AS gain_of_owned_shares,
       round(COALESCE(gss.value, 0) + COALESCE(oss.gain_of_owned_shares, 0)
             + COALESCE(d.value, 0) + COALESCE(bi.value, 0), 2) AS estimated_gain,
       round(COALESCE(gss.value, 0) + COALESCE(oss.gain_of_owned_shares, 0)
             + COALESCE(d.value, 0) + COALESCE(bi.value, 0)
             - e.commision - e.tax - COALESCE(d.commision, 0) - COALESCE(d.tax, 0)
             - COALESCE(bi.commision, 0) - COALESCE(bi.tax, 0), 2) AS estimated_gain_costs_inc,
       cb.value + COALESCE(oss.market_value_base_currency, 0) AS estimated_value,
       COALESCE(round(ab.income - ab.outcome, 2), 0) AS annual_balance,
       COALESCE(round(mb.income - mb.outcome, 2), 0) AS month_balance
FROM public.portfolios p
LEFT JOIN cache c ON c.portfolio_id = p.portfolio_id
LEFT JOIN dividend d ON d.portfolio_id = p.portfolio_id
LEFT JOIN bondinterest bi ON bi.portfolio_id = p.portfolio_id
LEFT JOIN expenditure e ON e.portfolio_id = p.portfolio_id
LEFT JOIN gain_of_sold_shares gss ON gss.portfolio_id = p.portfolio_id
LEFT JOIN owned_shares_summary oss ON oss.portfolio_id = p.portfolio_id
LEFT JOIN annual_balance ab ON ab.portfolio_id = p.portfolio_id
LEFT JOIN month_balance mb ON mb.portfolio_id = p.portfolio_id
CROSS JOIN LATERAL (
    SELECT round(COALESCE(c.value, 0) - COALESCE(c.commision, 0)
                 - COALESCE(e.value, 0) - COALESCE(e.commision, 0) - COALESCE(e.tax, 0), 2) AS value
) cb;

COMMIT;
