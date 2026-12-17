BEGIN;

ALTER TABLE public.securities RENAME COLUMN ticker_bankier TO provider_ticker;
ALTER TABLE public.securities ALTER COLUMN provider_ticker TYPE text;

COMMIT;
