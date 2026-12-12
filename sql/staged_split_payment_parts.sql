-- Staged schema: no existing order behavior changes until integration is enabled.
create table public.order_payment_parts (
 id uuid primary key default gen_random_uuid(),
 order_id uuid not null references public.orders(id) on delete restrict,
 part_no smallint not null check (part_no in (1,2)),
 method text not null check (method in ('pix','card','cash')),
 channel text not null check (channel in ('online','delivery','pickup')),
 amount_cents bigint not null check (amount_cents > 0),
 status text not null default 'pending' check (status in ('pending','confirmed','cancelled','refunded')),
 confirmed_at timestamptz,
 confirmed_by uuid,
 provider_reference text unique,
 collected_by_driver uuid,
 remitted_at timestamptz,
 remitted_by uuid,
 created_at timestamptz not null default now(),
 unique(order_id,part_no),
 check (method <> 'cash' or channel <> 'online'),
 check (channel <> 'online' or amount_cents >= 200),
 check (status <> 'confirmed' or confirmed_at is not null),
 check (remitted_at is null or (status='confirmed' and collected_by_driver is not null and remitted_by is not null))
);
alter table public.order_payment_parts enable row level security;
revoke all on public.order_payment_parts from public, anon, authenticated;
grant select,insert,update on public.order_payment_parts to service_role;
create function public.validate_order_payment_parts() returns trigger
language plpgsql set search_path = '' as $$
declare oid uuid; expected bigint; actual bigint; n integer; methods integer;
begin
 oid := case when tg_op='DELETE' then old.order_id else new.order_id end;
 if tg_op='UPDATE' and new.order_id<>old.order_id then raise exception 'Payment order is immutable'; end if;
 select round(total*100)::bigint into expected from public.orders where id=oid for update;
 select count(*),coalesce(sum(amount_cents),0),count(distinct method) into n,actual,methods from public.order_payment_parts where order_id=oid;
 if n<>2 or actual<>expected or methods<>2 then raise exception 'Invalid split payment allocation'; end if;
 return null;
end $$;
revoke all on function public.validate_order_payment_parts() from public, anon, authenticated;
create constraint trigger order_payment_parts_balance after insert or update or delete on public.order_payment_parts deferrable initially deferred for each row execute function public.validate_order_payment_parts();
