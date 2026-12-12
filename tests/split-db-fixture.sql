-- Disposable PostgreSQL fixture. Structure only; no production data.
create role anon nologin;
create role authenticated nologin;
create role service_role nologin bypassrls;
create schema auth;
grant usage on schema public,auth to anon,authenticated,service_role;
create table auth.users(id uuid primary key,email text);
create function auth.uid() returns uuid language sql stable as $$select nullif(current_setting('request.jwt.claim.sub',true),'')::uuid$$;
create table public.profiles(id uuid primary key,role text,is_active boolean default true);
create function public.cash_can_operate() returns boolean language sql stable security definer set search_path='' as $$select exists(select 1 from public.profiles where id=auth.uid() and is_active and role in ('admin','caixa'))$$;
create function public.cash_can_view_financials() returns boolean language sql stable security definer set search_path='' as $$select exists(select 1 from public.profiles where id=auth.uid() and is_active and role='admin')$$;
revoke all on function public.cash_can_operate(),public.cash_can_view_financials() from public,anon;
grant execute on function public.cash_can_operate(),public.cash_can_view_financials() to authenticated;
create table public.cash_closings (
id uuid default gen_random_uuid(),
opened_at timestamp with time zone default now(),
closed_at timestamp with time zone,
opened_by_user_id uuid,
opened_by_email text,
closed_by_user_id uuid,
closed_by_email text,
opening_amount numeric default 0,
cash_sales_total numeric default 0,
pix_sales_total numeric default 0,
card_sales_total numeric default 0,
online_sales_total numeric default 0,
delivery_fee_total numeric default 0,
expenses_total numeric default 0,
withdrawals_total numeric default 0,
supplies_total numeric default 0,
expected_cash_amount numeric default 0,
counted_cash_amount numeric,
difference_amount numeric,
status text default 'aberto'::text,
notes text,
created_at timestamp with time zone default now(),
updated_at timestamp with time zone default now(),
primary key (id)
);
create table public.orders (
id uuid default gen_random_uuid(),
order_number text,
customer_name text,
delivery_type text,
items jsonb default '[]'::jsonb,
subtotal numeric(10,2) default 0,
delivery_fee numeric(10,2) default 0,
total numeric(10,2) default 0,
payment_method text,
payment_status text default 'aguardando'::text,
status text default 'novo'::text,
notes text,
location jsonb,
whatsapp_sent boolean default false,
created_at timestamp with time zone default now(),
updated_at timestamp with time zone default now(),
customer_phone text,
troco numeric(10,2),
payment_provider text,
payment_url text,
paid_amount numeric(10,2),
capture_method text,
transaction_nsu text,
receipt_url text,
paid_at timestamp with time zone,
tracking_token uuid default gen_random_uuid(),
whatsapp_opt_in boolean default false,
customer_notified_at timestamp with time zone,
customer_notification_error text,
customer_address_text text,
order_source text default 'site'::text,
printed_at timestamp with time zone,
table_number integer,
cancelled_at timestamp with time zone,
cancelled_by_user_id uuid,
cancelled_by_email text,
cancel_reason text,
deleted_at timestamp with time zone,
deleted_by_user_id uuid,
deleted_by_email text,
delete_reason text,
created_by_user_id uuid,
created_by_email text,
paid_by_user_id uuid,
paid_by_email text,
handled_by_user_id uuid,
handled_by_email text,
discount_amount numeric default 0,
discount_reason text,
discount_by_user_id uuid,
discount_by_email text,
refunded_at timestamp with time zone,
refunded_by_user_id uuid,
refunded_by_email text,
refund_amount numeric default 0,
refund_reason text,
courtesy_amount numeric default 0,
courtesy_reason text,
courtesy_by_user_id uuid,
courtesy_by_email text,
accepted_at timestamp with time zone,
preparing_at timestamp with time zone,
ready_at timestamp with time zone,
out_for_delivery_at timestamp with time zone,
delivered_at timestamp with time zone,
finished_at timestamp with time zone,
driver_id uuid,
driver_name text,
delivery_started_at timestamp with time zone,
delivery_completed_at timestamp with time zone,
driver_fee numeric default 0,
notified_preparing_at timestamp with time zone,
notified_out_for_delivery_at timestamp with time zone,
notified_ready_at timestamp with time zone,
notified_cancelled_at timestamp with time zone,
printed_items_count integer default 0,
notified_payment_confirmed_at timestamp with time zone,
checkout_key uuid,
primary key (id)
);
create table public.print_agent_dispatches (
order_id uuid,
claim_id uuid default gen_random_uuid(),
owner_hash text,
start_count integer,
end_count integer,
initial_print boolean,
legacy boolean,
claimed_at timestamp with time zone default now(),
confirmed_at timestamp with time zone,
primary key (order_id)
);
create unique index orders_checkout_key_uidx on public.orders(checkout_key);
alter table public.orders enable row level security;
grant select,insert,update,delete on public.orders to anon,authenticated,service_role;
grant all on public.print_agent_dispatches,public.cash_closings to service_role;
create policy "orders public insert" on public.orders for insert to anon,authenticated with check(true);
create policy "orders authenticated read" on public.orders for select to authenticated using(auth.uid() is not null);
create policy "orders authenticated update" on public.orders for update to authenticated using(auth.uid() is not null) with check(auth.uid() is not null);
create policy "orders authenticated delete" on public.orders for delete to authenticated using(auth.uid() is not null);
insert into auth.users values ('11111111-1111-4111-8111-111111111111','fixture-admin@example.invalid'),('22222222-2222-4222-8222-222222222222','fixture-customer@example.invalid');
insert into public.profiles values ('11111111-1111-4111-8111-111111111111','admin',true),('22222222-2222-4222-8222-222222222222','cliente',true);
