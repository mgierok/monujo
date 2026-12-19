BEGIN;

ALTER TABLE public.securities
    ADD CONSTRAINT securities_leverage_check CHECK (leverage > 0 AND leverage < 'Infinity'::numeric),
    ADD CONSTRAINT securities_ticker_leverage_key UNIQUE (ticker, leverage);

ALTER TABLE public.operations
    ALTER COLUMN value SET NOT NULL,
    ADD CONSTRAINT operations_value_check CHECK (value >= 0 AND value < 'Infinity'::numeric);

ALTER TABLE public.price_adjustments
    ADD CONSTRAINT price_adjustments_exchange_rate_check
        CHECK (exchange_rate > 0 AND exchange_rate < 'Infinity'::numeric);

-- Store the referenced multiplier so the foreign key prevents changes
-- to the leverage of a security that has transaction history.
ALTER TABLE public.transactions
    ADD COLUMN leverage numeric,
    ADD CONSTRAINT transactions_transaction_id_date_key UNIQUE (transaction_id, date),
    ADD CONSTRAINT transactions_ticker_leverage_fkey
        FOREIGN KEY (ticker, leverage) REFERENCES public.securities (ticker, leverage)
        MATCH FULL ON UPDATE RESTRICT ON DELETE RESTRICT NOT VALID;

CREATE FUNCTION public.set_transaction_leverage() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    SELECT s.leverage INTO NEW.leverage
    FROM public.securities s
    WHERE s.ticker = NEW.ticker;

    RETURN NEW;
END;
$$;

CREATE TRIGGER transactions_set_leverage
    BEFORE INSERT OR UPDATE OF ticker ON public.transactions
    FOR EACH ROW EXECUTE FUNCTION public.set_transaction_leverage();

-- The referenced transaction date is cascaded on date changes, so the
-- local check also enforces chronology when a transaction is edited.
ALTER TABLE public.price_adjustments
    ADD COLUMN transaction_date date,
    ADD CONSTRAINT price_adjustments_date_check CHECK (date >= transaction_date),
    ADD CONSTRAINT price_adjustments_transaction_date_fkey
        FOREIGN KEY (transaction_id, transaction_date)
        REFERENCES public.transactions (transaction_id, date)
        MATCH FULL ON UPDATE CASCADE ON DELETE CASCADE NOT VALID;

CREATE FUNCTION public.set_price_adjustment_transaction_date() RETURNS trigger
    LANGUAGE plpgsql
    SET search_path TO 'pg_catalog', 'public'
    AS $$
BEGIN
    SELECT t.date INTO NEW.transaction_date
    FROM public.transactions t
    WHERE t.transaction_id = NEW.transaction_id;

    RETURN NEW;
END;
$$;

CREATE TRIGGER price_adjustments_set_transaction_date
    BEFORE INSERT OR UPDATE OF transaction_id ON public.price_adjustments
    FOR EACH ROW EXECUTE FUNCTION public.set_price_adjustment_transaction_date();

CREATE INDEX transactions_portfolio_date_idx
    ON public.transactions (portfolio_id, date, transaction_id);

CREATE INDEX transactions_ticker_portfolio_date_idx
    ON public.transactions (ticker, portfolio_id, date, transaction_id);

CREATE INDEX operations_portfolio_date_idx
    ON public.operations (portfolio_id, date, operation_id);

CREATE INDEX price_adjustments_transaction_id_date_idx
    ON public.price_adjustments (transaction_id, date);

COMMIT;
