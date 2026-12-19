BEGIN;

ALTER TABLE public.securities ALTER COLUMN quotes_source DROP NOT NULL;

COMMIT;
