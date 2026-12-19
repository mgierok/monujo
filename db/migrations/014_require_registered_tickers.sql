BEGIN;

-- Register all historical tickers and resolve unidentified quotes before
-- applying these constraints.
ALTER TABLE public.securities
    ADD CONSTRAINT securities_ticker_check CHECK (trim(ticker) <> '');

ALTER TABLE public.transactions
    ADD CONSTRAINT transactions_ticker_fkey FOREIGN KEY (ticker)
    REFERENCES public.securities(ticker) ON UPDATE RESTRICT ON DELETE RESTRICT;

ALTER TABLE public.quotes
    ADD CONSTRAINT quotes_ticker_fkey FOREIGN KEY (ticker)
    REFERENCES public.securities(ticker) ON UPDATE RESTRICT ON DELETE RESTRICT;

ALTER TABLE public.latest_quotes
    ADD CONSTRAINT latest_quotes_ticker_fkey FOREIGN KEY (ticker)
    REFERENCES public.securities(ticker) ON UPDATE RESTRICT ON DELETE RESTRICT;

COMMIT;
