-- K-ERA automatic product SKU migration. Run once in Supabase SQL Editor.
create sequence if not exists public.kera_product_sku_seq start 1;
alter table public.products add column if not exists sku text;

-- Assign SKUs to existing products that do not have one.
update public.products
set sku = 'KER-' || lpad(nextval('public.kera_product_sku_seq')::text, 6, '0')
where sku is null or btrim(sku) = '';

-- Ensure future products receive a unique SKU automatically.
alter table public.products
  alter column sku set default ('KER-' || lpad(nextval('public.kera_product_sku_seq')::text, 6, '0'));
alter table public.products alter column sku set not null;
create unique index if not exists products_sku_unique_idx on public.products (sku);
