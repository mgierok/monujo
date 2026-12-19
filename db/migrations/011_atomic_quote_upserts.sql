BEGIN;

-- Quote writers use INSERT ... ON CONFLICT after this migration.
DROP TRIGGER quotes_before_insert_trigger ON public.quotes;
DROP TRIGGER latest_quotes_before_insert_trigger ON public.latest_quotes;

DROP FUNCTION public.quotes_before_insert();
DROP FUNCTION public.latest_quotes_before_insert();

COMMIT;
