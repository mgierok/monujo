BEGIN;

SET LOCAL search_path = pg_catalog, public;

DROP TRIGGER transactions_after_insert ON public.transactions;
DROP FUNCTION public.transactions_after_insert();

DO $$
DECLARE
    dependent_views text[];
    view_definition text;
    old_owner name;
    read_grant record;
BEGIN
    -- Capture view definitions before renaming the table, so references
    -- bind to the new view when the definitions are reapplied.
    SELECT array_agg(format('CREATE OR REPLACE VIEW %I.%I AS %s',
                            n.nspname, v.relname, pg_get_viewdef(v.oid)))
    INTO dependent_views
    FROM (
        SELECT DISTINCT r.ev_class
        FROM pg_depend d
        JOIN pg_rewrite r ON r.oid = d.objid
        WHERE d.classid = 'pg_rewrite'::regclass
          AND d.refclassid = 'pg_class'::regclass
          AND d.refobjid = 'public.disposals'::regclass
    ) AS dependencies
    JOIN pg_class v ON v.oid = dependencies.ev_class
    JOIN pg_namespace n ON n.oid = v.relnamespace
    WHERE v.relkind = 'v';

    ALTER TABLE public.disposals RENAME TO disposals_legacy;

    CREATE VIEW public.disposals AS
    WITH cumulative_quantities AS (
        SELECT transaction_id, portfolio_id, ticker, date, shares,
               sum(abs(shares)) OVER (
                   PARTITION BY portfolio_id, ticker, sign(shares)
                   ORDER BY date, transaction_id
                   ROWS BETWEEN UNBOUNDED PRECEDING AND CURRENT ROW
               ) AS end_quantity
        FROM public.transactions
    ), quantity_ranges AS (
        SELECT transaction_id, portfolio_id, ticker, date, shares,
               end_quantity - abs(shares) AS start_quantity,
               end_quantity
        FROM cumulative_quantities
    ), matches AS (
        SELECT
            CASE WHEN (b.date, b.transaction_id) < (s.date, s.transaction_id)
                 THEN b.transaction_id ELSE s.transaction_id END AS in_transaction_id,
            CASE WHEN (b.date, b.transaction_id) < (s.date, s.transaction_id)
                 THEN s.transaction_id ELSE b.transaction_id END AS out_transaction_id,
            CASE WHEN (b.date, b.transaction_id) < (s.date, s.transaction_id)
                 THEN 1 ELSE -1 END *
                (least(b.end_quantity, s.end_quantity) -
                 greatest(b.start_quantity, s.start_quantity)) AS disposed_shares
        FROM quantity_ranges b
        JOIN quantity_ranges s ON b.portfolio_id = s.portfolio_id
                              AND b.ticker = s.ticker
                              AND b.shares > 0 AND s.shares < 0
                              AND b.end_quantity > s.start_quantity
                              AND s.end_quantity > b.start_quantity
    )
    SELECT in_transaction_id, out_transaction_id, disposed_shares, true AS disposed
    FROM matches
    UNION ALL
    SELECT out_transaction_id, in_transaction_id, -disposed_shares, false AS disposed
    FROM matches;

    -- Replacing existing views retains their identities and permissions.
    FOREACH view_definition IN ARRAY coalesce(dependent_views, ARRAY[]::text[])
    LOOP
        EXECUTE view_definition;
    END LOOP;

    SELECT pg_get_userbyid(relowner)
    INTO old_owner
    FROM pg_class
    WHERE oid = 'public.disposals_legacy'::regclass;

    -- Carry over the old table's read permissions, including grant options.
    FOR read_grant IN
        SELECT a.grantee, bool_or(a.is_grantable) AS is_grantable
        FROM pg_class c
        CROSS JOIN LATERAL aclexplode(c.relacl) a
        WHERE c.oid = 'public.disposals_legacy'::regclass
          AND a.privilege_type = 'SELECT'
          AND a.grantee <> c.relowner
        GROUP BY a.grantee
    LOOP
        EXECUTE format('GRANT SELECT ON public.disposals TO %s%s',
                       CASE WHEN read_grant.grantee = 0 THEN 'PUBLIC'
                            ELSE quote_ident(pg_get_userbyid(read_grant.grantee)) END,
                       CASE WHEN read_grant.is_grantable THEN ' WITH GRANT OPTION'
                            ELSE '' END);
    END LOOP;

    EXECUTE format('ALTER VIEW public.disposals OWNER TO %I', old_owner);

    DROP TABLE public.disposals_legacy;
END;
$$;

COMMIT;
