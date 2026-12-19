BEGIN;

ALTER TABLE public.portfolios
    ADD COLUMN automatic_funding boolean NOT NULL DEFAULT false;

ALTER TABLE public.operations
    ADD COLUMN transaction_id integer,
    ADD CONSTRAINT operations_transaction_id_key UNIQUE (transaction_id),
    ADD CONSTRAINT operations_transaction_id_fkey
        FOREIGN KEY (transaction_id) REFERENCES public.transactions (transaction_id)
        ON UPDATE CASCADE ON DELETE CASCADE;

-- Associate the previously reconstructed cash movements with their trades.
WITH funding AS (
    SELECT t.transaction_id, t.portfolio_id, t.date, t.shares,
           t.shares * t.price * t.exchange_rate * COALESCE(s.leverage, 1)
           + t.commision + t.tax AS amount
    FROM public.transactions t
    LEFT JOIN public.securities s ON s.ticker = t.ticker
    WHERE t.portfolio_id IN (3, 6, 7, 8)
)
UPDATE public.operations o
SET transaction_id = f.transaction_id
FROM funding f
WHERE o.portfolio_id = f.portfolio_id
  AND o.date = f.date
  AND o.description = format('Reconstructed cash flow for transaction %s', f.transaction_id)
  AND o.type = CASE WHEN f.amount > 0 OR (f.amount = 0 AND f.shares > 0)
                    THEN 'deposit'::public.financing_operation
                    ELSE 'withdraw'::public.financing_operation END
  AND o.value = abs(f.amount)
  AND o.commision = 0
  AND o.tax = 0;

DO $$
BEGIN
    IF EXISTS (
        SELECT 1
        FROM public.transactions t
        WHERE t.portfolio_id IN (3, 6, 7, 8)
          AND NOT EXISTS (
              SELECT 1 FROM public.operations o
              WHERE o.transaction_id = t.transaction_id
          )
    ) THEN
        RAISE EXCEPTION 'Missing matching reconstructed cash movements for portfolios 3, 6, 7 or 8';
    END IF;
END;
$$;

UPDATE public.portfolios
SET automatic_funding = true
WHERE portfolio_id IN (3, 6, 7, 8);

CREATE FUNCTION public.sync_transaction_funding() RETURNS trigger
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
           + NEW.commision + NEW.tax
    INTO amount;

    INSERT INTO public.operations (
        portfolio_id, date, type, value, description, commision, tax, transaction_id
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
        0,
        NEW.transaction_id
    )
    ON CONFLICT (transaction_id) DO UPDATE
    SET portfolio_id = EXCLUDED.portfolio_id,
        date = EXCLUDED.date,
        type = EXCLUDED.type,
        value = EXCLUDED.value,
        description = EXCLUDED.description,
        commision = EXCLUDED.commision,
        tax = EXCLUDED.tax;

    RETURN NEW;
END;
$$;

CREATE TRIGGER transactions_sync_funding
AFTER INSERT OR UPDATE ON public.transactions
FOR EACH ROW EXECUTE FUNCTION public.sync_transaction_funding();

COMMIT;
