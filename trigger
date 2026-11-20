CREATE OR REPLACE FUNCTION t1_set_modification_date()
RETURNS trigger
LANGUAGE plpgsql
AS $$
BEGIN
    NEW.modification_date := now();
    RETURN NEW;
END;
$$;

CREATE TRIGGER trg_t1_modification_date
BEFORE UPDATE
ON t1
FOR EACH ROW
WHEN (OLD IS DISTINCT FROM NEW)
EXECUTE FUNCTION t1_set_modification_date();
