-- Deploy only after the application and Worker pass integration tests.
-- All values are integer centavos. Each order has exactly two allocations.
begin;
alter table public.orders add column if not exists split_plan jsonb;
alter table public.orders add column if not exists split_summary jsonb;
alter table public.orders add column if not exists split_link_claim uuid;
create table public.order_payment_parts (
 id uuid primary key default gen_random_uuid(),
 order_id uuid not null references public.orders(id) on delete restrict,
 part_no smallint not null check(part_no in(1,2)),
 method text not null check(method in('pix','card','cash','online')),
 channel text not null check(channel in('online','delivery','pickup')),
 amount_cents bigint not null check(amount_cents between 1 and 100000000),
 status text not null default 'pending' check(status in('pending','confirmed','refunded','cancelled')),
 confirmed_at timestamptz, confirmed_by uuid,
 provider_reference text unique,
 collected_by_driver uuid, remitted_at timestamptz, remitted_by uuid,
 created_at timestamptz not null default now(),
 unique(order_id,part_no),
 check(channel <> 'online' or (method <> 'cash' and amount_cents >= 200)),
 check(method <> 'online' or (channel='online' and status='pending')),
 check(status <> 'confirmed' or confirmed_at is not null),
 check(remitted_at is null or (method='cash' and collected_by_driver is not null and remitted_by is not null))
);
alter table public.order_payment_parts enable row level security;
revoke all on public.order_payment_parts from public,anon,authenticated;
grant select,insert,update on public.order_payment_parts to service_role;
-- Public clients can request a plan, not declare a payment received.
-- Restrict only split rows; legacy policies stay unchanged.
create policy "split orders staff read" on public.orders as restrictive for select to authenticated
using (payment_method is distinct from 'split' or (select public.cash_can_operate()));
create policy "split orders staff update" on public.orders as restrictive for update to authenticated
using (payment_method is distinct from 'split' or (select public.cash_can_operate()))
with check (payment_method is distinct from 'split' or (select public.cash_can_operate()));
create policy "split orders no direct delete" on public.orders as restrictive for delete to authenticated,anon
using (payment_method is distinct from 'split');
create function public.split_check_balance() returns trigger language plpgsql security definer set search_path='' as $$
declare oid uuid; expected bigint; actual bigint; n int; distinct_methods int;
begin
 oid:=case when tg_op='DELETE' then old.order_id else new.order_id end;
 if tg_op='UPDATE' and old.order_id is distinct from new.order_id then raise exception 'Parcela não transferível'; end if;
 select round(total*100)::bigint into expected from public.orders where id=oid and payment_method='split';
 select count(*),coalesce(sum(amount_cents),0),count(distinct method) into n,actual,distinct_methods from public.order_payment_parts where order_id=oid;
 if n<>2 or expected is null or actual<>expected or distinct_methods<>2 then raise exception 'Divisão inconsistente'; end if;
 return null;
end $$;
revoke all on function public.split_check_balance() from public,anon,authenticated;
create constraint trigger split_check_balance after insert or update or delete on public.order_payment_parts
deferrable initially deferred for each row execute function public.split_check_balance();
create function public.split_validate_order() returns trigger language plpgsql set search_path='' as $$
declare a jsonb; b jsonb; c bigint; d bigint; expected bigint;
begin
 if tg_op='UPDATE' then
   if current_user not in ('postgres','service_role','supabase_admin') and
     (new.split_plan is distinct from old.split_plan or new.split_summary is distinct from old.split_summary or
      new.split_link_claim is distinct from old.split_link_claim or
      (old.split_plan is not null and new.driver_id is distinct from old.driver_id and
       exists(select 1 from jsonb_array_elements(coalesce(old.split_summary,'[]'::jsonb)) as p where p->>'collected_by_driver' is not null)) or
      ((old.split_plan is not null or new.payment_method='split') and
       (new.checkout_key is distinct from old.checkout_key or new.payment_method is distinct from old.payment_method or new.payment_status is distinct from old.payment_status or
        new.paid_at is distinct from old.paid_at or new.paid_amount is distinct from old.paid_amount or
        new.total is distinct from old.total or new.payment_provider is distinct from old.payment_provider or
        new.payment_url is distinct from old.payment_url or new.capture_method is distinct from old.capture_method or
        new.transaction_nsu is distinct from old.transaction_nsu or new.refund_amount is distinct from old.refund_amount or new.refunded_at is distinct from old.refunded_at or
        new.discount_amount is distinct from old.discount_amount or new.courtesy_amount is distinct from old.courtesy_amount or new.deleted_at is distinct from old.deleted_at or
        new.status is distinct from old.status and
          (new.status='cancelado' or (new.status='finalizado' and old.payment_status<>'pago') or old.status='aguardando_pagamento')))) then
      raise exception 'Use os controles de pagamento dividido' using errcode='42501';
   end if;
   return new;
 end if;
 if new.payment_method is distinct from 'split' then
   if new.split_plan is not null or new.split_summary is not null or new.split_link_claim is not null then
     raise exception 'Plano de pagamento inválido' using errcode='22023';
   end if;
   return new;
 end if;
 if new.order_source is distinct from 'site' or new.delivery_type not in ('delivery','pickup') or
    new.checkout_key is null or jsonb_typeof(new.split_plan) is distinct from 'array' then
    raise exception 'Plano inválido' using errcode='22023';
 end if;
 if jsonb_array_length(new.split_plan)<>2 then raise exception 'Informe duas parcelas' using errcode='22023'; end if;
 a:=new.split_plan->0; b:=new.split_plan->1;
 if jsonb_typeof(a->'amount_cents') is distinct from 'number' or jsonb_typeof(b->'amount_cents') is distinct from 'number'
    or (a->>'amount_cents') !~ '^[0-9]{1,9}$' or (b->>'amount_cents') !~ '^[0-9]{1,9}$' then
    raise exception 'Valores inválidos' using errcode='22023';
 end if;
 c:=(a->>'amount_cents')::bigint; d:=(b->>'amount_cents')::bigint; expected:=round(new.total*100)::bigint;
 if expected is null or c<=0 or d<=0 or c+d<>expected or
    a->>'method' is null or b->>'method' is null or a->>'method'=b->>'method' or
    b->>'method' not in ('cash','pix','card') or
    b->>'channel' is distinct from new.delivery_type then raise exception 'Divisão inválida' using errcode='22023'; end if;
 if a->>'channel'='online' then
   if c<200 or not ((a->>'method'='online' and b->>'method'='cash') or (a->>'method'='card' and b->>'method' in ('cash','pix'))) then
    raise exception 'Combinação online inválida' using errcode='22023';
   end if;
   new.status:='aguardando_pagamento'; new.payment_status:='aguardando_pagamento';
 else
   if a->>'channel' is distinct from new.delivery_type or a->>'method' not in ('pix','card','cash') then
     raise exception 'Combinação inválida' using errcode='22023';
   end if;
   new.status:='novo'; new.payment_status:='pagamento_na_entrega';
 end if;
 new.split_plan:=jsonb_build_array(jsonb_build_object('method',a->>'method','channel',a->>'channel','amount_cents',c),jsonb_build_object('method',b->>'method','channel',b->>'channel','amount_cents',d));
 new.split_summary:=null; new.split_link_claim:=null;
 new.driver_id:=null; new.driver_name:=null; new.driver_fee:=0;
 new.created_by_user_id:=null; new.created_by_email:=null; new.handled_by_user_id:=null; new.handled_by_email:=null;
 new.cancelled_at:=null; new.cancelled_by_user_id:=null; new.cancelled_by_email:=null; new.cancel_reason:=null;
 new.deleted_at:=null; new.deleted_by_user_id:=null; new.deleted_by_email:=null; new.delete_reason:=null;
 new.printed_at:=null; new.printed_items_count:=0;
 new.accepted_at:=null; new.preparing_at:=null; new.ready_at:=null; new.out_for_delivery_at:=null;
 new.delivered_at:=null; new.finished_at:=null; new.delivery_started_at:=null; new.delivery_completed_at:=null; new.paid_at:=null; new.paid_amount:=0;
 new.payment_provider:=null; new.payment_url:=null; new.capture_method:=null; new.transaction_nsu:=null;
 new.receipt_url:=null; new.paid_by_user_id:=null; new.paid_by_email:=null;
 new.refund_amount:=0; new.refunded_at:=null; new.discount_amount:=0; new.courtesy_amount:=0;
 return new;
end $$;
revoke all on function public.split_validate_order() from public,anon,authenticated;
create trigger split_validate_order before insert or update on public.orders for each row execute function public.split_validate_order();
create function public.split_refresh(p_order uuid) returns void language plpgsql set search_path='' as $$
declare s jsonb; paid bigint; pending_online boolean; n int;
begin
 select jsonb_agg(jsonb_build_object('part_no',part_no,'method',method,'channel',channel,'amount_cents',amount_cents,'status',status,'confirmed_at',confirmed_at,'collected_by_driver',collected_by_driver,'remitted_at',remitted_at) order by part_no),
 coalesce(sum(amount_cents) filter(where status='confirmed'),0),
 coalesce(bool_or(channel='online' and status='pending'),false),count(*) filter(where status='confirmed')
 into s,paid,pending_online,n from public.order_payment_parts where order_id=p_order;
 update public.orders set split_summary=s, paid_amount=paid::numeric/100,
 payment_status=case when n=2 then 'pago' when n=1 then 'parcialmente_pago' when pending_online then 'aguardando_pagamento' else 'pagamento_na_entrega' end,
 paid_at=case when n=2 then coalesce(paid_at,now()) else null end,
 status=case when status='aguardando_pagamento' and not pending_online then 'novo' else status end,
 updated_at=now() where id=p_order;
end $$;
revoke all on function public.split_refresh(uuid) from public,anon,authenticated;
create function public.split_init_order() returns trigger language plpgsql security definer set search_path='' as $$
begin
 insert into public.order_payment_parts(order_id,part_no,method,channel,amount_cents)
 select new.id,ordinality::smallint,v->>'method',v->>'channel',(v->>'amount_cents')::bigint
 from jsonb_array_elements(new.split_plan) with ordinality as q(v,ordinality);
 perform public.split_refresh(new.id);
 return null;
end $$;
revoke all on function public.split_init_order() from public,anon,authenticated;
create trigger split_init_order after insert on public.orders for each row when(new.payment_method='split') execute function public.split_init_order();
create function public.split_claim_link(p_order uuid,p_key uuid) returns jsonb language plpgsql security definer set search_path='' as $$
declare o public.orders%rowtype; a public.order_payment_parts%rowtype; claim uuid;
begin
 select * into o from public.orders where id=p_order and checkout_key=p_key and payment_method='split' for update;
 if not found or o.status is distinct from 'aguardando_pagamento' then raise exception 'Pedido indisponível'; end if;
 select * into a from public.order_payment_parts where order_id=o.id and channel='online' and status='pending';
 if not found then raise exception 'Parcela indisponível'; end if;
 if o.payment_url is not null then return jsonb_build_object('url',o.payment_url); end if;
 if o.split_link_claim is not null then return jsonb_build_object('pending',true); end if;
 claim:=gen_random_uuid(); update public.orders set split_link_claim=claim where id=o.id;
 return jsonb_build_object('claim',claim,'amount_cents',a.amount_cents,'method',a.method,'order_number',o.order_number);
end $$;
revoke all on function public.split_claim_link(uuid,uuid) from public,anon,authenticated;
grant execute on function public.split_claim_link(uuid,uuid) to service_role;
create function public.split_store_link(p_order uuid,p_claim uuid,p_url text) returns boolean language plpgsql security definer set search_path='' as $$
begin
 if p_url is null or p_url !~ '^https://[a-zA-Z0-9.-]+/' then raise exception 'URL inválida'; end if;
 update public.orders set payment_url=p_url where id=p_order and split_link_claim=p_claim and payment_url is null and payment_method='split';
 return found;
end $$;
revoke all on function public.split_store_link(uuid,uuid,text) from public,anon,authenticated;
grant execute on function public.split_store_link(uuid,uuid,text) to service_role;
create function public.split_confirm_online(p_order uuid,p_amount bigint,p_method text,p_ref text) returns boolean language plpgsql security definer set search_path='' as $$
declare o public.orders%rowtype; a public.order_payment_parts%rowtype;
begin
 select * into o from public.orders where id=p_order and payment_method='split' for update;
 if not found or o.status='cancelado' or o.split_link_claim is null then raise exception 'Pedido indisponível'; end if;
 select * into a from public.order_payment_parts where order_id=p_order and channel='online' for update;
 if not found or p_amount is distinct from a.amount_cents or p_method is null or p_method not in ('pix','card') or nullif(btrim(p_ref),'') is null then raise exception 'Pagamento divergente'; end if;
 if a.status='confirmed' then
   if a.provider_reference=p_ref and a.method=p_method then return true; end if;
   raise exception 'Segunda transação exige conciliação';
 end if;
 if a.status<>'pending' or (a.method<>'online' and a.method<>p_method) then raise exception 'Método divergente'; end if;
 update public.order_payment_parts set status='confirmed',confirmed_at=now(),method=p_method,provider_reference=p_ref where id=a.id;
 perform public.split_refresh(p_order); return true;
end $$;
revoke all on function public.split_confirm_online(uuid,bigint,text,text) from public,anon,authenticated;
grant execute on function public.split_confirm_online(uuid,bigint,text,text) to service_role;
create function public.split_confirm_manual(p_order uuid,p_part smallint,p_driver_cash boolean default false) returns boolean language plpgsql security definer set search_path='' as $$
declare o public.orders%rowtype; a public.order_payment_parts%rowtype;
begin
 if not public.cash_can_operate() then raise exception 'Não autorizado' using errcode='42501'; end if;
 select * into o from public.orders where id=p_order and payment_method='split' for update;
 if not found or o.status='cancelado' then raise exception 'Pedido indisponível'; end if;
 select * into a from public.order_payment_parts where order_id=p_order and part_no=p_part for update;
 if not found or a.channel='online' then raise exception 'Confirme via InfinitePay'; end if;
 if a.status='confirmed' then return true; end if;
 if a.status<>'pending' then raise exception 'Parcela indisponível'; end if;
 if a.method='cash' and a.channel='delivery' and (not coalesce(p_driver_cash,false) or o.driver_id is null) then raise exception 'Entregador não atribuído'; end if;
 if coalesce(p_driver_cash,false) and (a.method<>'cash' or a.channel<>'delivery' or o.driver_id is null) then raise exception 'Repasse inválido'; end if;
 if exists(select 1 from public.order_payment_parts where order_id=p_order and channel='online' and status='pending') then raise exception 'Confirme primeiro o pagamento online'; end if;
 update public.order_payment_parts set status='confirmed',confirmed_at=now(),confirmed_by=auth.uid(),collected_by_driver=case when p_driver_cash then o.driver_id else null end where id=a.id;
 perform public.split_refresh(p_order); return true;
end $$;
revoke all on function public.split_confirm_manual(uuid,smallint,boolean) from public,anon;
grant execute on function public.split_confirm_manual(uuid,smallint,boolean) to authenticated;
create function public.split_remit_cash(p_order uuid,p_part smallint) returns boolean language plpgsql security definer set search_path='' as $$
declare a public.order_payment_parts%rowtype;
begin
 if not public.cash_can_operate() then raise exception 'Não autorizado' using errcode='42501'; end if;
 perform 1 from public.orders where id=p_order and payment_method='split' for update;
 if not found then raise exception 'Pedido indisponível'; end if;
 select * into a from public.order_payment_parts where order_id=p_order and part_no=p_part for update;
 if not found or a.status<>'confirmed' or a.method<>'cash' or a.collected_by_driver is null then raise exception 'Repasse inválido'; end if;
 if a.remitted_at is not null then return true; end if;
 update public.order_payment_parts set remitted_at=now(),remitted_by=auth.uid() where id=a.id;
 perform public.split_refresh(p_order); return true;
end $$;
revoke all on function public.split_remit_cash(uuid,smallint) from public,anon;
grant execute on function public.split_remit_cash(uuid,smallint) to authenticated;
create function public.split_cancel_unpaid(p_order uuid,p_reason text) returns boolean language plpgsql security definer set search_path='' as $$
declare o public.orders%rowtype;
begin
 if not public.cash_can_operate() then raise exception 'Não autorizado' using errcode='42501'; end if;
 if nullif(btrim(p_reason),'') is null or length(p_reason)>1000 then raise exception 'Motivo inválido'; end if;
 select * into o from public.orders where id=p_order and payment_method='split' for update;
 if not found or o.split_link_claim is not null or exists(select 1 from public.order_payment_parts where order_id=p_order and status='confirmed') then raise exception 'Necessária conciliação antes de cancelar'; end if;
 update public.order_payment_parts set status='cancelled',method=case when method='online' then 'pix' else method end where order_id=p_order;
 perform public.split_refresh(p_order);
 update public.orders set status='cancelado',payment_status='cancelado',cancelled_at=now(),cancelled_by_user_id=auth.uid(),cancel_reason=btrim(p_reason) where id=p_order;
 return true;
end $$;
revoke all on function public.split_cancel_unpaid(uuid,text) from public,anon;
grant execute on function public.split_cancel_unpaid(uuid,text) to authenticated;
-- Only managers can obtain aggregate cash totals.
create function public.split_receipt_totals(p_start timestamptz,p_end timestamptz)
returns table(cash numeric,pix numeric,card numeric,online numeric,driver_cash_pending numeric)
language plpgsql stable security definer set search_path='' as $$
begin
 if not public.cash_can_view_financials() then raise exception 'Não autorizado' using errcode='42501'; end if;
 return query select
 coalesce(sum(amount_cents) filter(where method='cash' and coalesce(remitted_at,case when collected_by_driver is null then confirmed_at end)>=p_start and coalesce(remitted_at,case when collected_by_driver is null then confirmed_at end)<p_end),0)::numeric/100,
 coalesce(sum(amount_cents) filter(where method='pix' and channel<>'online' and confirmed_at>=p_start and confirmed_at<p_end),0)::numeric/100,
 coalesce(sum(amount_cents) filter(where method='card' and channel<>'online' and confirmed_at>=p_start and confirmed_at<p_end),0)::numeric/100,
 coalesce(sum(amount_cents) filter(where channel='online' and confirmed_at>=p_start and confirmed_at<p_end),0)::numeric/100,
 coalesce(sum(amount_cents) filter(where collected_by_driver is not null and remitted_at is null),0)::numeric/100
 from public.order_payment_parts where status='confirmed';
end $$;
revoke all on function public.split_receipt_totals(timestamptz,timestamptz) from public,anon;
grant execute on function public.split_receipt_totals(timestamptz,timestamptz) to authenticated;
-- Public status lookup requires the unguessable per-attempt key; returns no personal data.
create function public.split_public_state(p_order uuid,p_key uuid) returns jsonb language plpgsql stable security definer set search_path='' as $$
declare result jsonb;
begin
 select jsonb_build_object('order_number',order_number,'payment_status',payment_status,'status',status,'parts',coalesce((select jsonb_agg(jsonb_build_object('part_no',p.part_no,'method',p.method,'channel',p.channel,'amount_cents',p.amount_cents,'status',p.status) order by p.part_no) from public.order_payment_parts p where p.order_id=orders.id),'[]'::jsonb))
 into result from public.orders where id=p_order and checkout_key=p_key and payment_method='split';
 return result;
end $$;
revoke all on function public.split_public_state(uuid,uuid) from public;
grant execute on function public.split_public_state(uuid,uuid) to anon,authenticated;
create or replace function public.close_cash_register(
  input_cash_id uuid,
  input_counted_amount numeric,
  input_notes text default null
)
returns boolean language plpgsql security definer set search_path = ''
as $$
declare
  register_row public.cash_closings%rowtype;
  closed_time timestamptz := pg_catalog.now();
  paid_cash numeric := 0;
  paid_pix numeric := 0;
  paid_card numeric := 0;
  paid_online numeric := 0;
  paid_fees numeric := 0;
  expected_amount numeric := 0;
begin
  if not public.cash_can_operate() then
    raise exception 'Acesso ao caixa não autorizado' using errcode = '42501';
  end if;
  if input_cash_id is null then
    raise exception 'Caixa inválido' using errcode = '22023';
  end if;
  if input_counted_amount is null
     or input_counted_amount < 0 or input_counted_amount > 10000000
     or input_counted_amount::text = 'NaN' then
    raise exception 'Valor contado inválido' using errcode = '22023';
  end if;
  if length(coalesce(input_notes,'')) > 1000 then
    raise exception 'Observação muito longa' using errcode = '22023';
  end if;

  select * into register_row
  from public.cash_closings
  where id = input_cash_id and status = 'aberto'
  for update;
  if not found then
    raise exception 'Caixa não está aberto' using errcode = '22023';
  end if;

  select
    coalesce(sum(o.total) filter (where o.payment_method = 'dinheiro'), 0),
    coalesce(sum(o.total) filter (where o.payment_method = 'pix_loja'), 0),
    coalesce(sum(o.total) filter (where o.payment_method = 'cartao_maquininha'), 0),
    coalesce(sum(o.total) filter (
      where o.payment_method not in ('pix_loja', 'cartao_maquininha')
        and (
          o.payment_provider = 'infinitepay'
          or o.capture_method is not null and o.capture_method <> ''
          or lower(coalesce(o.payment_method,'')) like '%pix%'
          or lower(coalesce(o.payment_method,'')) like '%card%'
          or lower(coalesce(o.payment_method,'')) like '%online%'
        )
    ), 0),
    coalesce(sum(o.delivery_fee), 0)
  into paid_cash, paid_pix, paid_card, paid_online, paid_fees
  from public.orders o
  where o.status is distinct from 'cancelado'
    and o.payment_method is distinct from 'split'
    and o.paid_at between register_row.opened_at and closed_time;

  -- Parcels are counted at actual receipt, cash held by a driver only at remittance.
  -- Keep this calculation in the SECURITY DEFINER close RPC, not the public client.
  select paid_cash + coalesce(sum(p.amount_cents) filter(where p.method='cash' and
    coalesce(p.remitted_at,case when p.collected_by_driver is null then p.confirmed_at end) >= register_row.opened_at and
    coalesce(p.remitted_at,case when p.collected_by_driver is null then p.confirmed_at end) < closed_time),0)::numeric/100,
    paid_pix + coalesce(sum(p.amount_cents) filter(where p.method='pix' and p.channel<>'online' and p.confirmed_at>=register_row.opened_at and p.confirmed_at<closed_time),0)::numeric/100,
    paid_card + coalesce(sum(p.amount_cents) filter(where p.method='card' and p.channel<>'online' and p.confirmed_at>=register_row.opened_at and p.confirmed_at<closed_time),0)::numeric/100,
    paid_online + coalesce(sum(p.amount_cents) filter(where p.channel='online' and p.confirmed_at>=register_row.opened_at and p.confirmed_at<closed_time),0)::numeric/100
  into paid_cash,paid_pix,paid_card,paid_online
  from public.order_payment_parts p where p.status='confirmed';
  select paid_fees+coalesce(sum(o.delivery_fee),0) into paid_fees from public.orders o
    where o.payment_method='split' and o.status is distinct from 'cancelado' and o.paid_at>=register_row.opened_at and o.paid_at<closed_time;
  expected_amount := coalesce(register_row.opening_amount,0) + paid_cash;

  update public.cash_closings
  set closed_at = closed_time, status = 'fechado',
      closed_by_user_id = auth.uid(),
      closed_by_email = (select u.email from auth.users u where u.id = auth.uid()),
      cash_sales_total = paid_cash, pix_sales_total = paid_pix,
      card_sales_total = paid_card, online_sales_total = paid_online,
      delivery_fee_total = paid_fees,
      expected_cash_amount = expected_amount,
      counted_cash_amount = round(input_counted_amount,2),
      difference_amount = round(input_counted_amount,2) - expected_amount,
      notes = nullif(btrim(input_notes),''),
      updated_at = closed_time
  where id = register_row.id;

  return true;
end;
$$;
create or replace function public.claim_daylanches_print(p_owner text,p_legacy boolean)
returns jsonb language plpgsql security invoker set search_path='' as $$
declare o public.orders%rowtype; d public.print_agent_dispatches%rowtype; n integer; first_print boolean; start_at integer; result jsonb; review_count integer;
begin
 select count(*) into review_count from public.print_agent_dispatches q join public.orders t on t.id=q.order_id
 where q.confirmed_at is null and q.claimed_at<now()-interval '2 minutes' and t.deleted_at is null and t.status<>'cancelado';
 select t.* into o from public.orders t
 where t.deleted_at is null and t.status<>'cancelado' and (t.payment_method is distinct from 'split' or t.status<>'aguardando_pagamento')
 and jsonb_typeof(t.items)='array' and jsonb_array_length(t.items)>0
 and (t.printed_at is null or (t.order_source='balcao' and t.table_number is not null and t.printed_at is not null and t.created_at>=now()-interval '24 hours' and jsonb_array_length(t.items)>coalesce(t.printed_items_count,0)))
 and not exists (select 1 from public.print_agent_dispatches q where q.order_id=t.id and q.confirmed_at is null and (not q.legacy or q.claimed_at>now()-interval '5 minutes'))
 order by t.created_at asc,t.id limit 1 for update of t skip locked;
 if not found then return jsonb_build_object('orders','[]'::jsonb,'review_count',review_count,'protocol',2); end if;
 first_print:=o.printed_at is null;
 start_at:=case when first_print then 0 else coalesce(o.printed_items_count,0) end;
 n:=jsonb_array_length(o.items);
 insert into public.print_agent_dispatches(order_id,owner_hash,start_count,end_count,initial_print,legacy)
 values(o.id,p_owner,start_at,n,first_print,p_legacy)
 on conflict(order_id) do update set claim_id=gen_random_uuid(),owner_hash=excluded.owner_hash,start_count=excluded.start_count,end_count=excluded.end_count,initial_print=excluded.initial_print,legacy=excluded.legacy,claimed_at=now(),confirmed_at=null
 where print_agent_dispatches.confirmed_at is not null or (print_agent_dispatches.legacy and print_agent_dispatches.claimed_at<=now()-interval '5 minutes')
 returning * into d;
 if not found then return jsonb_build_object('orders','[]'::jsonb,'review_count',review_count,'protocol',2); end if;
 result:=jsonb_build_object('id',o.id,'order_number',o.order_number,'created_at',o.created_at,'customer_name',o.customer_name,'customer_phone',o.customer_phone,'delivery_type',o.delivery_type,'order_source',o.order_source,'table_number',o.table_number,'payment_method',o.payment_method,'split_summary',o.split_summary,'payment_status',o.payment_status,'paid_at',o.paid_at,'status',o.status,'subtotal',o.subtotal,'delivery_fee',o.delivery_fee,'total',o.total,'items',o.items,'notes',o.notes,'customer_address_text',o.customer_address_text,'location',o.location,'printed_at',o.printed_at,'printed_items_count',o.printed_items_count,'printed_items_count_before',start_at,'print_claim_id',d.claim_id,'is_addition',not first_print);
 if not first_print then
 select jsonb_set(result,'{items}',coalesce(jsonb_agg(e.value order by e.ordinality),'[]'::jsonb)) into result from jsonb_array_elements(o.items) with ordinality e where e.ordinality>start_at;
 end if;
 return jsonb_build_object('orders',jsonb_build_array(result),'review_count',review_count,'protocol',2);
end $$;
notify pgrst,'reload schema';
commit;
