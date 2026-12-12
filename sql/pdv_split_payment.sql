-- Staff-only, atomic confirmation of two local receipts for an existing PDV order.
begin;
alter table public.order_payment_parts drop constraint order_payment_parts_channel_check;
alter table public.order_payment_parts add constraint order_payment_parts_channel_check check(channel in ('online','delivery','pickup','balcao'));
alter table public.orders drop constraint split_release_online_cash;
alter table public.orders add constraint split_release_online_cash check (
 payment_method is distinct from 'split' or
 (split_plan is not null and (
  (coalesce(split_plan->0->>'channel' in ('delivery','pickup'),false) and coalesce(split_plan->1->>'channel' in ('delivery','pickup'),false))
  or (coalesce(split_plan->0->>'channel'='online',false) and coalesce(split_plan->0->>'method'='online',false) and coalesce(split_plan->1->>'method'='cash',false) and coalesce(split_plan->1->>'channel' in ('delivery','pickup'),false))
  or (order_source='balcao' and delivery_type='balcao' and coalesce(split_plan->0->>'channel'='balcao',false) and coalesce(split_plan->1->>'channel'='balcao',false))
 ))
);
create function public.pdv_confirm_split_payment(p_order uuid,p_total_cents bigint,p_first_method text,p_first_cents bigint,p_second_method text,p_cash_holder text default 'store')
returns boolean language plpgsql security definer set search_path='' as $$
declare o public.orders%rowtype; ch text; received_at timestamptz; actor_email text; plan jsonb; register_id uuid; second_cents bigint;
begin
 if not public.cash_can_operate() then raise exception 'Acesso ao caixa não autorizado' using errcode='42501';end if;
 if p_total_cents is null or p_total_cents<2 or p_total_cents>100000000 or p_first_cents is null or p_first_cents<=0 or p_first_cents>=p_total_cents or
 p_first_method is null or p_second_method is null or p_first_method not in ('pix','card','cash') or p_second_method not in ('pix','card','cash') or p_first_method=p_second_method then
 raise exception 'Informe dois meios diferentes e valores positivos' using errcode='22023';end if;
 if p_cash_holder is null or p_cash_holder not in ('store','driver') then raise exception 'Informe onde o dinheiro foi recebido' using errcode='22023';end if;
 select * into o from public.orders where id=p_order for update;
 if not found or o.order_source is distinct from 'balcao' or coalesce(o.delivery_type,'') not in ('balcao','delivery') or o.deleted_at is not null or o.status='cancelado' then raise exception 'Pedido presencial indisponível' using errcode='22023';end if;
 second_cents:=p_total_cents-p_first_cents;
 ch:=o.delivery_type;
 plan:=jsonb_build_array(jsonb_build_object('method',p_first_method,'channel',ch,'amount_cents',p_first_cents),jsonb_build_object('method',p_second_method,'channel',ch,'amount_cents',second_cents));
 -- Retrying the same completed request cannot create two receipts.
 if o.payment_method='split' then
  if o.payment_status='pago' and o.split_plan=plan and exists(select 1 from public.order_payment_parts p where p.order_id=o.id and p.part_no=1 and p.status='confirmed') and
  exists(select 1 from public.order_payment_parts p where p.order_id=o.id and p.part_no=2 and p.status='confirmed') and (p_cash_holder='driver')=exists(select 1 from public.order_payment_parts p where p.order_id=o.id and p.collected_by_driver is not null) then return true;end if;
  raise exception 'Pedido já possui pagamento dividido. Atualize a comanda.' using errcode='22023';
 end if;
 if o.paid_at is not null or coalesce(o.paid_amount,0)<>0 or coalesce(o.payment_status,'') not in ('pendente','pagamento_na_entrega') or coalesce(o.payment_method,'') not in ('a_definir','dinheiro','pix_loja','cartao_maquininha') or o.transaction_nsu is not null or o.payment_url is not null or coalesce(o.refund_amount,0)>0 then raise exception 'Pedido já possui recebimento ou cobrança. Atualize a comanda.' using errcode='22023';end if;
 if round(o.total*100)::bigint is distinct from p_total_cents then raise exception 'O total da comanda mudou. Atualize e confira os valores.' using errcode='22023';end if;
 if p_cash_holder='driver' and (ch<>'delivery' or o.driver_id is null or 'cash' not in (p_first_method,p_second_method)) then raise exception 'Atribua um entregador antes de registrar dinheiro com ele.' using errcode='22023';end if;
 select id into register_id from public.cash_closings where status='aberto' order by opened_at desc limit 1 for update;
 if not found then raise exception 'Abra o caixa antes de confirmar o pagamento.' using errcode='22023';end if;
 received_at:=clock_timestamp();
 select email into actor_email from auth.users where id=auth.uid();
 update public.orders set payment_method='split',split_plan=plan,checkout_key=coalesce(checkout_key,gen_random_uuid()),updated_at=received_at where id=o.id;
 insert into public.order_payment_parts(order_id,part_no,method,channel,amount_cents,status,confirmed_at,confirmed_by,collected_by_driver)
 values(o.id,1,p_first_method,ch,p_first_cents,'confirmed',received_at,auth.uid(),case when p_first_method='cash' and p_cash_holder='driver' then o.driver_id end),
 (o.id,2,p_second_method,ch,second_cents,'confirmed',received_at,auth.uid(),case when p_second_method='cash' and p_cash_holder='driver' then o.driver_id end);
 perform public.split_refresh(o.id);
 update public.orders set paid_at=received_at,paid_by_user_id=auth.uid(),paid_by_email=actor_email,updated_at=received_at where id=o.id;
 return true;
end $$;
revoke all on function public.pdv_confirm_split_payment(uuid,bigint,text,bigint,text,text) from public,anon;
grant execute on function public.pdv_confirm_split_payment(uuid,bigint,text,bigint,text,text) to authenticated;
-- A paid table cannot be changed by an old cart that was open before confirmation.
create function public.pdv_protect_split_items() returns trigger language plpgsql set search_path='' as $$
begin
 if old.order_source='balcao' and old.payment_method='split' and old.payment_status='pago' and
 (new.items is distinct from old.items or new.subtotal is distinct from old.subtotal or new.total is distinct from old.total) then
 raise exception 'Comanda paga. Abra um novo pedido.' using errcode='22023';end if;
 return new;
end $$;
revoke all on function public.pdv_protect_split_items() from public,anon,authenticated;
create trigger pdv_protect_split_items before update on public.orders for each row execute function public.pdv_protect_split_items();
CREATE OR REPLACE FUNCTION public.close_cash_register(input_cash_id uuid, input_counted_amount numeric, input_notes text DEFAULT NULL::text)
 RETURNS boolean
 LANGUAGE plpgsql
 SECURITY DEFINER
 SET search_path TO ''
AS $function$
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

  closed_time := pg_catalog.clock_timestamp();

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
$function$;
notify pgrst,'reload schema';
commit;
