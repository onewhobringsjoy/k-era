-- K-ERA Supabase schema. Run this once in Supabase SQL Editor.
create extension if not exists pgcrypto;

create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text,
  phone text,
  role text not null default 'customer' check (role in ('customer','admin')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create or replace function public.handle_new_user()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  insert into public.profiles (id, full_name, role)
  values (new.id, coalesce(new.raw_user_meta_data->>'full_name',''), 'customer')
  on conflict (id) do nothing;
  return new;
end; $$;
drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created after insert on auth.users
for each row execute procedure public.handle_new_user();

create or replace function public.protect_profile_role()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  if auth.uid() is not null and new.role is distinct from old.role and not exists (
    select 1 from public.profiles p where p.id = auth.uid() and p.role = 'admin'
  ) then
    raise exception 'Only an administrator can change account roles';
  end if;
  new.updated_at = now();
  return new;
end; $$;
drop trigger if exists protect_profile_role_trigger on public.profiles;
create trigger protect_profile_role_trigger before update on public.profiles
for each row execute procedure public.protect_profile_role();

create sequence if not exists public.kera_product_sku_seq start 1;

create table if not exists public.products (
  id uuid primary key default gen_random_uuid(),
  sku text not null unique default ('KER-' || lpad(nextval('public.kera_product_sku_seq')::text, 6, '0')),
  name text not null,
  category text not null,
  price numeric(12,2) not null check (price >= 0),
  tag text default 'NEW DROP',
  colors text default '',
  sizes text[] not null default array['S','M','L','XL','XXL'],
  stock integer not null default 0 check (stock >= 0),
  image_url text,
  image_path text,
  is_active boolean not null default true,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table if not exists public.orders (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete restrict,
  order_number text not null unique,
  customer_name text not null,
  customer_email text not null,
  customer_phone text not null,
  delivery_method text not null check (delivery_method in ('delivery','pickup')),
  delivery_address text,
  payment_method text not null check (payment_method in ('online','pickup')),
  subtotal numeric(12,2) not null check (subtotal >= 0),
  delivery_fee numeric(12,2) not null default 0 check (delivery_fee >= 0),
  total numeric(12,2) not null check (total >= 0),
  status text not null default 'pending_payment',
  payment_status text not null default 'pending',
  paystack_reference text unique,
  paid_at timestamptz,
  customer_note text,
  items jsonb not null default '[]'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  constraint pickup_payment_requires_pickup check (payment_method <> 'pickup' or delivery_method = 'pickup'),
  constraint delivery_requires_address check (delivery_method <> 'delivery' or nullif(trim(delivery_address),'') is not null)
);

create table if not exists public.reviews (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  customer_name text not null,
  rating integer not null check (rating between 1 and 5),
  comment text not null check (char_length(comment) between 3 and 1200),
  photo_url text,
  status text not null default 'pending' check (status in ('pending','approved','rejected')),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create or replace function public.is_admin(check_user uuid default auth.uid())
returns boolean language sql stable security definer set search_path = public as $$
  select exists(select 1 from public.profiles where id = check_user and role = 'admin');
$$;

alter table public.profiles enable row level security;
alter table public.products enable row level security;
alter table public.orders enable row level security;
alter table public.reviews enable row level security;

drop policy if exists "profiles read own or admin" on public.profiles;
create policy "profiles read own or admin" on public.profiles for select to authenticated using (id = auth.uid() or public.is_admin());
drop policy if exists "profiles update own or admin" on public.profiles;
create policy "profiles update own or admin" on public.profiles for update to authenticated using (id = auth.uid() or public.is_admin()) with check (id = auth.uid() or public.is_admin());

drop policy if exists "products public read active" on public.products;
create policy "products public read active" on public.products for select to anon, authenticated using (is_active = true or public.is_admin());
drop policy if exists "products admin insert" on public.products;
create policy "products admin insert" on public.products for insert to authenticated with check (public.is_admin());
drop policy if exists "products admin update" on public.products;
create policy "products admin update" on public.products for update to authenticated using (public.is_admin()) with check (public.is_admin());
drop policy if exists "products admin delete" on public.products;
create policy "products admin delete" on public.products for delete to authenticated using (public.is_admin());

drop policy if exists "orders customer or admin read" on public.orders;
create policy "orders customer or admin read" on public.orders for select to authenticated using (user_id = auth.uid() or public.is_admin());
drop policy if exists "orders customer insert own" on public.orders;
create policy "orders customer insert own" on public.orders for insert to authenticated with check (user_id = auth.uid() and payment_status in ('pending','unpaid') and status in ('pending_payment','awaiting_pickup_payment'));
drop policy if exists "orders admin update" on public.orders;
create policy "orders admin update" on public.orders for update to authenticated using (public.is_admin()) with check (public.is_admin());
drop policy if exists "orders admin delete" on public.orders;
create policy "orders admin delete" on public.orders for delete to authenticated using (public.is_admin());

drop policy if exists "reviews public read approved" on public.reviews;
create policy "reviews public read approved" on public.reviews for select to anon, authenticated using (status = 'approved' or user_id = auth.uid() or public.is_admin());
drop policy if exists "reviews customer submit pending" on public.reviews;
create policy "reviews customer submit pending" on public.reviews for insert to authenticated with check (user_id = auth.uid() and status = 'pending');
drop policy if exists "reviews admin update" on public.reviews;
create policy "reviews admin update" on public.reviews for update to authenticated using (public.is_admin()) with check (public.is_admin());
drop policy if exists "reviews admin delete" on public.reviews;
create policy "reviews admin delete" on public.reviews for delete to authenticated using (public.is_admin());

-- Public buckets are used for storefront display. Only admins can upload product images.
insert into storage.buckets (id,name,public,file_size_limit,allowed_mime_types)
values ('product-images','product-images',true,5242880,array['image/jpeg','image/png','image/webp'])
on conflict (id) do update set public=true,file_size_limit=5242880,allowed_mime_types=array['image/jpeg','image/png','image/webp'];
insert into storage.buckets (id,name,public,file_size_limit,allowed_mime_types)
values ('review-photos','review-photos',true,3145728,array['image/jpeg','image/png','image/webp'])
on conflict (id) do update set public=true,file_size_limit=3145728,allowed_mime_types=array['image/jpeg','image/png','image/webp'];

drop policy if exists "product images public view" on storage.objects;
create policy "product images public view" on storage.objects for select to anon, authenticated using (bucket_id='product-images');
drop policy if exists "product images admin upload" on storage.objects;
create policy "product images admin upload" on storage.objects for insert to authenticated with check (bucket_id='product-images' and public.is_admin());
drop policy if exists "product images admin update" on storage.objects;
create policy "product images admin update" on storage.objects for update to authenticated using (bucket_id='product-images' and public.is_admin()) with check (bucket_id='product-images' and public.is_admin());
drop policy if exists "product images admin delete" on storage.objects;
create policy "product images admin delete" on storage.objects for delete to authenticated using (bucket_id='product-images' and public.is_admin());

drop policy if exists "review photos public view" on storage.objects;
create policy "review photos public view" on storage.objects for select to anon, authenticated using (bucket_id='review-photos');
drop policy if exists "customer upload own review photos" on storage.objects;
create policy "customer upload own review photos" on storage.objects for insert to authenticated with check (bucket_id='review-photos' and (storage.foldername(name))[1] = auth.uid()::text);
drop policy if exists "admin delete review photos" on storage.objects;
create policy "admin delete review photos" on storage.objects for delete to authenticated using (bucket_id='review-photos' and public.is_admin());
