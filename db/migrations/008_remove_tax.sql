BEGIN;

SET LOCAL search_path = pg_catalog, public;

ALTER VIEW public.portfolios_ext RENAME TO portfolios_ext_legacy;

CREATE VIEW public.portfolios_ext AS
WITH cache AS (
    SELECT o.portfolio_id,
           sum(CASE WHEN o.type = 'withdraw' THEN -o.value ELSE o.value END) AS value,
           sum(o.commision) AS commision
    FROM public.operations o
    GROUP BY o.portfolio_id
), dividend AS (
    SELECT o.portfolio_id, sum(o.value) AS value,
           sum(o.commision) AS commision
    FROM public.operations o
    WHERE o.type = 'dividend'
    GROUP BY o.portfolio_id
), bondinterest AS (
    SELECT o.portfolio_id, sum(o.value) AS value,
           sum(o.commision) AS commision
    FROM public.operations o
    WHERE o.type = 'bond interest'
    GROUP BY o.portfolio_id
), expenditure AS (
    SELECT t.portfolio_id,
           sum(t.shares * t.price * t.exchange_rate * COALESCE(s.leverage, 1)) AS value,
           sum(t.commision) AS commision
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
        SELECT t.portfolio_id, sum(t.commision) AS commision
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
    SELECT ar.portfolio_id, ar.outcome + ac.commision AS outcome, ar.income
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
        SELECT t.portfolio_id, sum(t.commision) AS commision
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
    SELECT mr.portfolio_id, mr.outcome + mc.commision AS outcome, mr.income
    FROM month_revenue mr
    JOIN month_costs mc ON mc.portfolio_id = mr.portfolio_id
)
SELECT p.portfolio_id,
       p.name,
       p.currency,
       cb.value AS cache_value,
       round(gss.value, 2) AS gain_of_sold_shares,
       e.commision,
       round(oss.gain_of_owned_shares, 2) AS gain_of_owned_shares,
       round(COALESCE(gss.value, 0) + COALESCE(oss.gain_of_owned_shares, 0)
             + COALESCE(d.value, 0) + COALESCE(bi.value, 0), 2) AS estimated_gain,
       round(COALESCE(gss.value, 0) + COALESCE(oss.gain_of_owned_shares, 0)
             + COALESCE(d.value, 0) + COALESCE(bi.value, 0)
             - e.commision - COALESCE(d.commision, 0)
             - COALESCE(bi.commision, 0), 2) AS estimated_gain_costs_inc,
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
                 - COALESCE(e.value, 0) - COALESCE(e.commision, 0), 2) AS value
) cb;

CREATE OR REPLACE FUNCTION public.sync_transaction_funding() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path = pg_catalog, public
AS $$
DECLARE
    fund_transaction boolean;
    amount numeric;
BEGIN
    SELECT p.automatic_funding INTO fund_transaction
    FROM public.portfolios p
    WHERE p.portfolio_id = NEW.portfolio_id;

    IF TG_OP = 'UPDATE' THEN
        IF NEW.portfolio_id = OLD.portfolio_id THEN
            -- A mode change applies to new trades. Keep existing linked
            -- movements synchronized without funding historical manual trades.
            SELECT EXISTS (
                SELECT 1 FROM public.operations o
                WHERE o.transaction_id = NEW.transaction_id
            ) INTO fund_transaction;
        ELSIF NOT fund_transaction THEN
            DELETE FROM public.operations WHERE transaction_id = NEW.transaction_id;
        END IF;
    END IF;

    IF NOT fund_transaction THEN
        RETURN NEW;
    END IF;

    SELECT NEW.shares * NEW.price * NEW.exchange_rate
           * COALESCE((SELECT s.leverage FROM public.securities s WHERE s.ticker = NEW.ticker), 1)
           + NEW.commision
    INTO amount;

    INSERT INTO public.operations (
        portfolio_id, date, type, value, description, commision, transaction_id
    )
    VALUES (
        NEW.portfolio_id,
        NEW.date,
        CASE WHEN amount > 0 OR (amount = 0 AND NEW.shares > 0)
             THEN 'deposit'::public.financing_operation
             ELSE 'withdraw'::public.financing_operation END,
        abs(amount),
        format('Automatic cash flow for transaction %s', NEW.transaction_id),
        0,
        NEW.transaction_id
    )
    ON CONFLICT (transaction_id) DO UPDATE
    SET portfolio_id = EXCLUDED.portfolio_id,
        date = EXCLUDED.date,
        type = EXCLUDED.type,
        value = EXCLUDED.value,
        description = EXCLUDED.description,
        commision = EXCLUDED.commision;

    RETURN NEW;
END;
$$;

-- Recreating the view removes its tax column. Keep its ownership and grants.
DO $$
DECLARE
    old_owner name;
    old_grant record;
BEGIN
    SELECT pg_get_userbyid(relowner)
    INTO old_owner
    FROM pg_class
    WHERE oid = 'public.portfolios_ext_legacy'::regclass;

    FOR old_grant IN
        SELECT a.grantee, a.privilege_type, bool_or(a.is_grantable) AS is_grantable
        FROM pg_class c
        CROSS JOIN LATERAL aclexplode(c.relacl) a
        WHERE c.oid = 'public.portfolios_ext_legacy'::regclass
          AND a.grantee <> c.relowner
        GROUP BY a.grantee, a.privilege_type
    LOOP
        EXECUTE format('GRANT %s ON public.portfolios_ext TO %s%s',
                       old_grant.privilege_type,
                       CASE WHEN old_grant.grantee = 0 THEN 'PUBLIC'
                            ELSE quote_ident(pg_get_userbyid(old_grant.grantee)) END,
                       CASE WHEN old_grant.is_grantable THEN ' WITH GRANT OPTION'
                            ELSE '' END);
    END LOOP;

    EXECUTE format('ALTER VIEW public.portfolios_ext OWNER TO %I', old_owner);
END;
$$;

DROP VIEW public.portfolios_ext_legacy;

-- Leave recorded cash movements intact, including linked historical operations.
ALTER TABLE public.transactions DROP COLUMN tax;
ALTER TABLE public.operations DROP COLUMN tax;

COMMIT;
