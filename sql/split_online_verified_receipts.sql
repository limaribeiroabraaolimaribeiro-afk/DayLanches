-- Verified provider receipts, including extra transactions that require refund/reconciliation.
begin;
alter table public.orders add column split_duplicate_count integer not null default 0 check(split_duplicate_count>=0);
create table public.split_online_duplicate_receipts (
 provider_reference text primary key,
 order_id uuid not null references public.orders(id) on delete restrict,
 amount_cents bigint not null check(amount_cents>=200),
 paid_amount_cents bigint not null check(paid_amount_cents>=amount_cents),
 method text not null check(method in ('pix','card')),
 verified_at timestamptz not null default now()
);
alter table public.split_online_duplicate_receipts enable row level security;
revoke all on public.split_online_duplicate_receipts from public,anon,authenticated;
grant select,insert on public.split_online_duplicate_receipts to service_role;
create function public.split_protect_duplicate_count() returns trigger language plpgsql set search_path='' as $$
begin
 if tg_op='INSERT' then new.split_duplicate_count:=0;
 elsif new.split_duplicate_count is distinct from old.split_duplicate_count and current_user not in ('postgres','service_role','supabase_admin') then
  raise exception 'Registro de conciliação protegido' using errcode='42501';
 end if;
 return new;
end $$;
revoke all on function public.split_protect_duplicate_count() from public,anon,authenticated;
create trigger split_protect_duplicate_count before insert or update on public.orders for each row execute function public.split_protect_duplicate_count();
create function public.split_accept_verified_payment(p_order uuid,p_amount bigint,p_paid_amount bigint,p_method text,p_ref text)
returns text language plpgsql security definer set search_path='' as $$
declare o public.orders%rowtype; a public.order_payment_parts%rowtype; inserted int;
begin
 if p_amount is null or p_amount<200 or p_paid_amount is null or p_paid_amount<p_amount or p_method is null or p_method not in ('pix','card') or nullif(btrim(p_ref),'') is null or length(p_ref)>200 then raise exception 'Pagamento inválido'; end if;
 select * into o from public.orders where id=p_order and payment_method='split' for update;
 if not found or o.status='cancelado' or o.split_link_claim is null or o.payment_url is null then raise exception 'Pedido indisponível'; end if;
 select * into a from public.order_payment_parts where order_id=p_order and channel='online' for update;
 if not found or a.amount_cents is distinct from p_amount then raise exception 'Pagamento divergente'; end if;
 if a.status='confirmed' then
   if a.provider_reference=p_ref and a.method=p_method then return 'already_confirmed'; end if;
   if a.provider_reference=p_ref then raise exception 'Método divergente'; end if;
   insert into public.split_online_duplicate_receipts(provider_reference,order_id,amount_cents,paid_amount_cents,method)
   values(p_ref,p_order,p_amount,p_paid_amount,p_method) on conflict(provider_reference) do nothing;
   get diagnostics inserted=row_count;
   if inserted=1 then update public.orders set split_duplicate_count=split_duplicate_count+1,updated_at=now() where id=p_order;
   elsif not exists(select 1 from public.split_online_duplicate_receipts where provider_reference=p_ref and order_id=p_order and amount_cents=p_amount and paid_amount_cents=p_paid_amount and method=p_method) then raise exception 'Transação divergente'; end if;
   return 'duplicate';
 end if;
 perform public.split_confirm_online(p_order,p_amount,p_method,p_ref);
 return 'confirmed';
end $$;
revoke all on function public.split_accept_verified_payment(uuid,bigint,bigint,text,text) from public,anon,authenticated;
grant execute on function public.split_accept_verified_payment(uuid,bigint,bigint,text,text) to service_role;
notify pgrst,'reload schema';
commit;
