
## Automatic stock reservation (new)

After deploying this update, run `stock-reservation-migration.sql` once in the Supabase SQL Editor. The migration reserves stock atomically when a new order is inserted, combines duplicate product lines by product ID, releases stock when an order is cancelled/deleted or its reservation expires, and commits the deduction when payment is confirmed. Online orders reserve stock for 15 minutes; payment-on-pickup orders reserve stock for 24 hours. Expiry cleanup is scheduled every minute using Supabase `pg_cron`. Existing orders are not retroactively reserved.

The `products.stock` value represents **currently available stock** after active reservations. When manually editing stock in the admin dashboard, enter the available quantity, not the total quantity including items already reserved for pending orders.

The migration removes the customer direct-insert policy on `orders`; checkout must go through `/api/orders/create`, which uses the server-side service-role key. Do not expose that key in browser code.

# K-ERA Store — deployment and setup

This project upgrades the supplied K-ERA storefront and keeps its visual identity. It includes a customer account area, product catalogue, shopping cart, checkout, order history, review submission with admin approval, an admin dashboard, Supabase Storage uploads, and Paystack server-side payment initialization/verification.

## Important: what is and is not finished

The project code and database setup scripts are included. The live Supabase schema, administrator account, Paystack credentials, and Vercel deployment must still be configured by the store owner. Those actions require access to your Supabase, Paystack, and Vercel accounts; they cannot be completed from this ZIP alone.

The ZIP originally supplied contained only `index.html`, `css/style.css`, and `js/script.js`. It did **not** contain the product `images/` directory. The original product names, categories, colours and prices are included in `seed-products.sql`; upload each actual product photo from the Admin dashboard after setup.

## 1. Supabase database

1. Open your Supabase project: `https://ckgejkfdeijmfpabnauc.supabase.co`.
2. Open **SQL Editor** → **New query**.
3. Copy all of `supabase-setup.sql` into the editor and run it once.
4. Run `seed-products.sql` in a second query to add the existing K-ERA catalogue. The seeded records initially have no product photos.
5. In **Authentication → URL Configuration**, set the Site URL to your deployed website URL and add the website URL (and local development URL if used) to the Redirect URLs.
6. In **Authentication → Providers → Email**, choose whether email confirmation should be required. If enabled, customers must confirm their email before signing in.

The SQL creates `profiles`, `products`, `orders`, and `reviews`, their row-level security policies, and the `product-images` and `review-photos` storage buckets.

## 2. Create the administrator account

1. Deploy the website or run it locally through a local web server.
2. On the storefront, click **Sign in** → **Create an account** and register the email address you want to use as the K-ERA administrator.
3. Confirm the email if Supabase email confirmation is enabled.
4. In Supabase SQL Editor, run the following query, replacing the email with your own:

```sql
update public.profiles
set role = 'admin'
where id = (
  select id from auth.users where email = 'YOUR-ADMIN-EMAIL@example.com'
);
```

5. Open `https://YOUR-VERCEL-DOMAIN/admin.html` and sign in with that account.

Do not make customers administrators. Admin role assignment must be done by the project owner in the Supabase SQL Editor.

## 3. Optional local development

Install Node.js, open a terminal in the `K-ERA` folder, run `npm install`, then run `npx vercel dev` and follow the prompts. Copy `.env.example` values into a local `.env` file and replace the server-only placeholders with your own secret values. Do not commit `.env`. A plain static file server can display the storefront, but checkout API routes require the Vercel development server.

## 4. Deploy to Vercel

1. Extract the ZIP.
2. Import the project folder `K-ERA` into Vercel (or upload it to a Git repository and import that repository).
3. Set the Vercel project Root Directory to `K-ERA` if the repository has a parent folder.
4. Framework preset: **Other**. Build command: leave blank. Output directory: `.`.
5. Add these Environment Variables in Vercel for **Production**, **Preview**, and **Development** as appropriate:

| Variable | Value |
|---|---|
| `SUPABASE_URL` | `https://ckgejkfdeijmfpabnauc.supabase.co` |
| `SUPABASE_SERVICE_ROLE_KEY` | Supabase **secret/service_role** key from Project Settings → API Keys (server-side only) |
| `PAYSTACK_SECRET_KEY` | Paystack **test** secret key initially; switch to live only after testing and Paystack activation |
| `APP_URL` | Your full deployed URL, e.g. `https://your-kera-domain.vercel.app` |

The Supabase service role key and Paystack secret key are secrets. Add them only to Vercel Environment Variables. **Never put either key in `config.js`, HTML, browser JavaScript, GitHub, or a public message.** The `sb_publishable_...` key in `config.js` is the browser-safe publishable key.

6. Deploy. After changing environment variables, redeploy the project.

## 5. Configure Paystack

1. Create or sign in to your Paystack business account and obtain your **test** public/secret keys.
2. Add the Paystack secret key to Vercel as `PAYSTACK_SECRET_KEY`. The secret is used only by the serverless API routes.
3. In Paystack Dashboard → Settings → API Keys & Webhooks, set the webhook URL to:

`https://YOUR-VERCEL-DOMAIN/api/paystack/webhook`

4. Test a successful payment and a failed/cancelled payment using Paystack test mode before enabling live payments.
5. When ready for real payments, complete Paystack's business verification/activation and replace the test secret with the live secret in Vercel. Redeploy.

The server verifies the Paystack transaction status, NGN currency, order owner, reference, and exact amount before marking an order paid. The webhook also validates Paystack's HMAC signature.

## 6. Store operation

### Admin (`/admin.html`)
- Add/edit/delete products and upload/replace product photos (JPG, PNG, WebP; up to 5 MB).
- View orders and update order status.
- Mark a pickup payment as received after collecting payment in person.
- Approve, reject, or delete customer reviews. Only approved reviews appear on the public storefront.
- See basic product/order/revenue/pending-review statistics.

### Customers
- Register and sign in.
- Manage their name and phone number.
- Browse products and add sizes/quantities to their bag.
- Checkout using online Paystack payment, or choose store pickup and pay on pickup.
- Select home delivery or store pickup. Payment on pickup is restricted to store pickup.
- See their order history and order/payment statuses in **My account**.
- Submit a review. It remains pending until an administrator approves it.

## 7. Current business settings

- Online payment: enabled (Paystack).
- Payment on pickup: enabled for store pickup.
- Home delivery: enabled.
- Store pickup: enabled.
- Customer reviews: admin approval required before public display.
- Product images: uploaded and managed in Admin → Products via Supabase Storage.
- WhatsApp contact number retained from the supplied site: `2349096914471`. Update `config.js` if this changes.

## 8. Important notes before taking real orders

- Delivery fees are currently set to ₦0 because K-ERA has not supplied delivery pricing/regions. Set delivery fees and rules before live launch if charges apply. The exact pickup address and collection hours have not yet been supplied; provide them to customers before enabling real store pickup.
- Add the store pickup address and collection hours to the site before enabling customer pickup orders.
- This version records stock quantities and prevents an order exceeding the current recorded stock, but it does not yet reserve/decrement inventory automatically. Keep stock updated from the admin side and reconcile orders before dispatch.
- Email/SMS order notifications are not configured. Customers can see orders in their account; admins can manage them in the dashboard.
- Review image uploads are optional and limited to 3 MB. Product images are limited to 5 MB.
- The frontend uses the Supabase JS CDN. A working internet connection is required.

## File map

- `index.html` — storefront, customer sign-in, checkout, review and account dialogs.
- `admin.html` — protected admin dashboard.
- `config.js` — browser-safe Supabase URL/publishable key and public contact settings.
- `js/script.js` — storefront/customer features.
- `js/admin.js` — admin dashboard features.
- `supabase-setup.sql` — schema, RLS policies, and storage buckets.
- `seed-products.sql` — original catalogue seed data.
- `api/orders/create.js` — server-side order creation and price validation.
- `api/paystack/` — secure Paystack initialize, verify, and webhook handlers.


## Automatic product serial numbers (SKU)
For an existing K-ERA Supabase project, run `sku-migration.sql` once in the Supabase SQL Editor before deploying this version. New products will receive an automatic unique product SKU (KER-000001, etc.). The website also displays a variant code formed from the product SKU, colour and size, so each ordered colour/size combination can be identified. Do not run the migration repeatedly unless needed; it is safe to re-run.
