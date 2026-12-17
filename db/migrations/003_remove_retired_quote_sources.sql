BEGIN;

ALTER TYPE public.quotes_source RENAME TO quotes_source_old;
CREATE TYPE public.quotes_source AS ENUM ('stooq', 'alphavantage', 'bankier', 'generali', 'eodhd');

ALTER TABLE public.securities
    ALTER COLUMN quotes_source TYPE public.quotes_source USING quotes_source::text::public.quotes_source;

DROP TYPE public.quotes_source_old;

COMMIT;
