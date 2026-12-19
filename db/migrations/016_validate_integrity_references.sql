BEGIN;

-- Populate the two new reference columns for existing rows before
-- applying this migration.
ALTER TABLE public.transactions
    ALTER COLUMN leverage SET NOT NULL,
    VALIDATE CONSTRAINT transactions_ticker_leverage_fkey,
    DROP CONSTRAINT transactions_ticker_fkey;

ALTER TABLE public.price_adjustments
    ALTER COLUMN transaction_date SET NOT NULL,
    VALIDATE CONSTRAINT price_adjustments_transaction_date_fkey,
    DROP CONSTRAINT price_adjustments_transaction_id_fkey;

COMMIT;
