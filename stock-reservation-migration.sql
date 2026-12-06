-- K-ERA automatic stock reservation and release
-- Run once in Supabase SQL Editor. New orders only are automatically reserved.

ALTER TABLE public.orders
  ADD COLUMN IF NOT EXISTS stock_reserved boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS stock_committed boolean NOT NULL DEFAULT false,
  ADD COLUMN IF NOT EXISTS reservation_expires_at timestamptz;

-- Do not allow customers to bypass the server-side checkout endpoint.
-- The API uses the Supabase service-role key, which bypasses RLS.
DROP POLICY IF EXISTS "orders customer insert own" ON public.orders;

CREATE OR REPLACE FUNCTION public.kera_manage_order_stock()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  item_row record;
  restored boolean;
BEGIN
  IF TG_OP = 'INSERT' THEN
    IF jsonb_typeof(NEW.items) <> 'array' OR jsonb_array_length(NEW.items) = 0 THEN
      RAISE EXCEPTION 'Order must contain at least one item';
    END IF;

    -- Aggregate duplicate product lines, then atomically decrement available stock.
    FOR item_row IN
      SELECT (x.value->>'product_id')::uuid AS product_id,
             SUM((x.value->>'quantity')::integer)::integer AS quantity
      FROM jsonb_array_elements(NEW.items) AS x(value)
      GROUP BY (x.value->>'product_id')::uuid
      ORDER BY (x.value->>'product_id')::uuid
    LOOP
      IF item_row.quantity IS NULL OR item_row.quantity < 1 THEN
        RAISE EXCEPTION 'Invalid item quantity';
      END IF;

      UPDATE public.products
      SET stock = stock - item_row.quantity,
          updated_at = now()
      WHERE id = item_row.product_id
        AND is_active = true
        AND stock >= item_row.quantity;

      IF NOT FOUND THEN
        RAISE EXCEPTION 'Insufficient stock for one or more products';
      END IF;
    END LOOP;

    NEW.stock_reserved := true;
    NEW.stock_committed := false;
    NEW.reservation_expires_at := CASE
      WHEN NEW.payment_method = 'online' THEN now() + interval '15 minutes'
      WHEN NEW.payment_method = 'pickup' THEN now() + interval '24 hours'
      ELSE NULL
    END;
    RETURN NEW;
  END IF;

  IF TG_OP = 'UPDATE' THEN
    -- Do not allow a late payment callback to revive an already-cancelled order.
    IF OLD.status = 'cancelled' AND NEW.payment_status = 'paid' THEN
      RAISE EXCEPTION 'This order was cancelled or expired; payment requires manual reconciliation';
    END IF;

    -- Cancellation/expiry: return reserved or committed stock exactly once.
    IF (NEW.status = 'cancelled' OR NEW.payment_status IN ('expired','failed'))
       AND (OLD.stock_reserved OR OLD.stock_committed) THEN
      FOR item_row IN
        SELECT (x.value->>'product_id')::uuid AS product_id,
               SUM((x.value->>'quantity')::integer)::integer AS quantity
        FROM jsonb_array_elements(OLD.items) AS x(value)
        GROUP BY (x.value->>'product_id')::uuid
        ORDER BY (x.value->>'product_id')::uuid
      LOOP
        UPDATE public.products
        SET stock = stock + item_row.quantity,
            updated_at = now()
        WHERE id = item_row.product_id;
      END LOOP;
      NEW.stock_reserved := false;
      NEW.stock_committed := false;
      NEW.reservation_expires_at := NULL;
      RETURN NEW;
    END IF;

    -- Payment received before expiry: keep stock deducted permanently.
    -- A late success after expiry is rejected for manual reconciliation.
    IF OLD.stock_reserved AND NEW.payment_status = 'paid'
       AND OLD.reservation_expires_at > now() THEN
      NEW.stock_reserved := false;
      NEW.stock_committed := true;
      NEW.reservation_expires_at := NULL;
    ELSIF OLD.stock_reserved AND NEW.payment_status = 'paid' THEN
      RAISE EXCEPTION 'Stock reservation expired; payment requires manual reconciliation';
    END IF;
    RETURN NEW;
  END IF;

  IF TG_OP = 'DELETE' THEN
    IF OLD.stock_reserved OR OLD.stock_committed THEN
      FOR item_row IN
        SELECT (x.value->>'product_id')::uuid AS product_id,
               SUM((x.value->>'quantity')::integer)::integer AS quantity
        FROM jsonb_array_elements(OLD.items) AS x(value)
        GROUP BY (x.value->>'product_id')::uuid
        ORDER BY (x.value->>'product_id')::uuid
      LOOP
        UPDATE public.products
        SET stock = stock + item_row.quantity,
            updated_at = now()
        WHERE id = item_row.product_id;
      END LOOP;
    END IF;
    RETURN OLD;
  END IF;
  RETURN NULL;
END;
$$;

DROP TRIGGER IF EXISTS kera_reserve_stock_on_order_insert ON public.orders;
CREATE TRIGGER kera_reserve_stock_on_order_insert
BEFORE INSERT ON public.orders
FOR EACH ROW EXECUTE FUNCTION public.kera_manage_order_stock();

DROP TRIGGER IF EXISTS kera_manage_stock_on_order_update ON public.orders;
CREATE TRIGGER kera_manage_stock_on_order_update
BEFORE UPDATE OF status, payment_status ON public.orders
FOR EACH ROW EXECUTE FUNCTION public.kera_manage_order_stock();

DROP TRIGGER IF EXISTS kera_restore_stock_on_order_delete ON public.orders;
CREATE TRIGGER kera_restore_stock_on_order_delete
BEFORE DELETE ON public.orders
FOR EACH ROW EXECUTE FUNCTION public.kera_manage_order_stock();

-- Expire reservations and restore stock. Schedule this function every minute below.
CREATE OR REPLACE FUNCTION public.kera_release_expired_reservations()
RETURNS integer
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, pg_temp
AS $$
DECLARE
  affected integer;
BEGIN
  UPDATE public.orders
  SET status = 'cancelled',
      payment_status = CASE WHEN payment_method = 'online' THEN 'expired' ELSE payment_status END,
      updated_at = now()
  WHERE stock_reserved = true
    AND reservation_expires_at IS NOT NULL
    AND reservation_expires_at <= now();
  GET DIAGNOSTICS affected = ROW_COUNT;
  RETURN affected;
END;
$$;

REVOKE ALL ON FUNCTION public.kera_manage_order_stock() FROM PUBLIC, anon, authenticated;
REVOKE ALL ON FUNCTION public.kera_release_expired_reservations() FROM PUBLIC, anon, authenticated;
GRANT EXECUTE ON FUNCTION public.kera_release_expired_reservations() TO service_role;

-- Supabase supports pg_cron on hosted projects. This job runs once per minute.
CREATE EXTENSION IF NOT EXISTS pg_cron WITH SCHEMA pg_catalog;
DO $$
BEGIN
  IF NOT EXISTS (
    SELECT 1 FROM cron.job WHERE jobname = 'kera-release-expired-reservations'
  ) THEN
    PERFORM cron.schedule(
      'kera-release-expired-reservations',
      '* * * * *',
      'SELECT public.kera_release_expired_reservations();'
    );
  END IF;
END;
$$;

-- Verify the scheduled job after migration:
-- SELECT jobname, schedule, command, active FROM cron.job
-- WHERE jobname = 'kera-release-expired-reservations';
