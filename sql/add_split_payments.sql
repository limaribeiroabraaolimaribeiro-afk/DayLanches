-- Pagamento dividido: versão candidata. Aplicar em homologação antes de publicar.
-- Valores monetários em centavos, separados do status de entrega.
begin;
alter table public.orders
  add column if not exists split_online_cents integer,
  add column if not exists split_checkout_claimed_at timestamptz,
  add column if not exists split_balance_method text,
  add column if not exists split_online_confirmed_at timestamptz,
  add column if not exists split_balance_received_at timestamptz,
  add column if not exists split_balance_received_by uuid,
  add column if not exists split_cash_remitted_at timestamptz,
  add column if not exists split_cash_remitted_by uuid;
alter table public.orders add constraint orders_split_plan_valid check (
  (split_online_cents is null and split_balance_method is null and split_online_confirmed_at is null
    and split_balance_received_at is null and split_balance_received_by is null
    and split_cash_remitted_at is null and split_cash_remitted_by is null and split_checkout_claimed_at is null)
  or
  (payment_method = 'split' and order_source = 'site'
    and checkout_key is not null and split_online_cents is not null and split_online_cents >= 200
    and total is not null and total * 100 = round(total * 100)
    and split_online_cents < total * 100
    and split_balance_method is not null
    and split_balance_method in ('dinheiro','pix_loja','cartao_maquininha')
    and (split_balance_received_at is null or split_online_confirmed_at is not null)
    and (split_balance_received_at is null) = (split_balance_received_by is null)
    and (split_cash_remitted_at is null) = (split_cash_remitted_by is null)
    and (split_cash_remitted_at is null or
        (split_balance_method='dinheiro' and split_balance_received_at is not null))
    and (paid_at is null or split_balance_received_at is not null)
    and (payment_status <> 'pago' or split_balance_received_at is not null))
);
alter table public.orders add constraint orders_split_method_requires_plan check (
  payment_method is distinct from 'split' or split_online_cents is not null
);

create unique index if not exists orders_split_checkout_unique on public.orders (checkout_key) where split_online_cents is not null;
create unique index if not exists orders_split_transaction_unique on public.orders (transaction_nsu) where split_online_cents is not null and transaction_nsu is not null;

create or replace function public.guard_split_order_payment()
returns trigger language plpgsql set search_path = '' as $$
begin
  if TG_OP = 'INSERT' then
    if new.split_online_cents is not null and
      (new.split_checkout_claimed_at is not null or new.split_online_confirmed_at is not null or new.split_balance_received_at is not null
       or new.split_cash_remitted_at is not null or new.paid_at is not null
       or new.paid_amount is not null or new.capture_method is not null
       or new.transaction_nsu is not null or new.receipt_url is not null
       or new.payment_url is not null or new.payment_status is distinct from 'aguardando_pagamento'
       or new.status is distinct from 'aguardando_pagamento'
       or new.payment_provider is distinct from 'infinitepay') then
      raise exception 'Pedido dividido deve iniciar sem confirmação' using errcode='23514';
    end if;
    return new;
  end if;
  if old.split_online_cents is null and new.split_online_cents is null then return new; end if;
  if old.split_online_cents is distinct from new.split_online_cents
     or old.split_balance_method is distinct from new.split_balance_method
     or old.checkout_key is distinct from new.checkout_key
     or old.order_number is distinct from new.order_number
     or old.total is distinct from new.total
     or old.payment_method is distinct from new.payment_method
     or old.order_source is distinct from new.order_source then
    raise exception 'Plano de pagamento imutável; use fluxo de ajuste autorizado' using errcode='23514';
  end if;
  if old.split_checkout_claimed_at is distinct from new.split_checkout_claimed_at or old.payment_url is distinct from new.payment_url then
    if current_user not in ('service_role','postgres') or old.split_online_confirmed_at is not null then
      raise exception 'Apenas o servidor cria a cobrança' using errcode='42501';
    end if;
  end if;
  if old.split_online_confirmed_at is distinct from new.split_online_confirmed_at
     or old.transaction_nsu is distinct from new.transaction_nsu
     or old.paid_amount is distinct from new.paid_amount
     or old.capture_method is distinct from new.capture_method then
    if current_user not in ('service_role','postgres') or old.split_online_confirmed_at is not null
       or new.split_online_confirmed_at is null or new.transaction_nsu is null
       or new.paid_amount is distinct from new.split_online_cents::numeric / 100
       or new.payment_status is distinct from 'parcialmente_pago' then
      raise exception 'Confirmação online inválida' using errcode='42501';
    end if;
  end if;
  if old.split_balance_received_at is distinct from new.split_balance_received_at
     or old.split_balance_received_by is distinct from new.split_balance_received_by
     or old.split_cash_remitted_at is distinct from new.split_cash_remitted_at
     or old.split_cash_remitted_by is distinct from new.split_cash_remitted_by then
    if current_user <> 'authenticated' then raise exception 'Operador do caixa obrigatório' using errcode='42501'; end if;
    if not public.cash_can_operate() then raise exception 'Operador do caixa obrigatório' using errcode='42501'; end if;
    if old.status = 'cancelado' or old.split_online_confirmed_at is null then
      raise exception 'Pedido não está disponível para acerto' using errcode='23514';
    end if;
    if old.split_balance_received_at is not null and
      (old.split_balance_received_at is distinct from new.split_balance_received_at
       or old.split_balance_received_by is distinct from new.split_balance_received_by) then
      raise exception 'Recebimento já registrado' using errcode='23514';
    end if;
    if old.split_cash_remitted_at is not null and
      (old.split_cash_remitted_at is distinct from new.split_cash_remitted_at
       or old.split_cash_remitted_by is distinct from new.split_cash_remitted_by) then
      raise exception 'Repasse já registrado' using errcode='23514';
    end if;
    if old.split_balance_received_at is null and new.split_balance_received_at is not null then
      new.split_balance_received_at := now();
      new.split_balance_received_by := auth.uid();
      new.paid_at := now();
      new.payment_status := 'pago';
    end if;
    if old.split_cash_remitted_at is null and new.split_cash_remitted_at is not null then
      new.split_cash_remitted_at := now();
      new.split_cash_remitted_by := auth.uid();
    end if;
  end if;
  if new.split_balance_received_at is null and (new.paid_at is not null or new.payment_status='pago') then
    raise exception 'Saldo ainda não recebido' using errcode='23514';
  end if;
  if old.paid_at is not null and new.paid_at is distinct from old.paid_at then
    raise exception 'Data de quitação imutável' using errcode='23514';
  end if;
  return new;
end;
$$;
revoke all on function public.guard_split_order_payment() from public, anon, authenticated;
create trigger orders_guard_split_payment before insert or update on public.orders
for each row execute function public.guard_split_order_payment();

-- Operações repetidas não registram novo recebimento; a autorização do caixa é feita no servidor.
create or replace function public.record_split_balance(input_order_id uuid, input_remit boolean default false)
returns boolean language plpgsql security invoker set search_path = '' as $$
declare o public.orders%rowtype;
begin
  if not public.cash_can_operate() then raise exception 'Sem permissão de caixa' using errcode='42501'; end if;
  select * into o from public.orders where id=input_order_id for update;
  if not found or o.split_online_cents is null or o.split_online_confirmed_at is null
     or o.status='cancelado' then raise exception 'Pedido dividido indisponível' using errcode='22023'; end if;
  if input_remit then
    if o.split_balance_method <> 'dinheiro' or o.split_balance_received_at is null then
      raise exception 'Não há dinheiro recebido para repassar' using errcode='22023';
    end if;
    if o.split_cash_remitted_at is not null then return true; end if;
    update public.orders set split_cash_remitted_at=now(),split_cash_remitted_by=auth.uid(),updated_at=now() where id=o.id;
  else
    if o.split_balance_received_at is not null then return true; end if;
    update public.orders set split_balance_received_at=now(),split_balance_received_by=auth.uid(),
      paid_at=now(),payment_status='pago',updated_at=now() where id=o.id;
    -- Retirada: o dinheiro recebido no balcão já está na loja.
    if o.delivery_type='pickup' and o.split_balance_method='dinheiro' then
      update public.orders set split_cash_remitted_at=now(),split_cash_remitted_by=auth.uid(),updated_at=now() where id=o.id;
    end if;
  end if;
  return true;
end;
$$;
revoke all on function public.record_split_balance(uuid,boolean) from public,anon;
grant execute on function public.record_split_balance(uuid,boolean) to authenticated;
create or replace function public.close_cash_register(
  input_cash_id uuid,
  input_counted_amount numeric,
  input_notes text default null
)
returns boolean language plpgsql security definer set search_path = ''
as $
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

  -- Lançamento por data de recebimento/repasse: não pelo valor total do pedido.
  select
    coalesce(sum(case when o.split_online_cents is null and o.payment_method in ('dinheiro','cash')
        and o.paid_at between register_row.opened_at and closed_time then o.total
      when o.split_balance_method='dinheiro'
        and o.split_cash_remitted_at between register_row.opened_at and closed_time
        then o.total-o.split_online_cents::numeric/100 else 0 end),0),
    coalesce(sum(case when o.split_online_cents is null and o.payment_method='pix_loja'
        and o.paid_at between register_row.opened_at and closed_time then o.total
      when o.split_balance_method='pix_loja'
        and o.split_balance_received_at between register_row.opened_at and closed_time
        then o.total-o.split_online_cents::numeric/100 else 0 end),0),
    coalesce(sum(case when o.split_online_cents is null and o.payment_method='cartao_maquininha'
        and o.paid_at between register_row.opened_at and closed_time then o.total
      when o.split_balance_method='cartao_maquininha'
        and o.split_balance_received_at between register_row.opened_at and closed_time
        then o.total-o.split_online_cents::numeric/100 else 0 end),0),
    coalesce(sum(case when o.split_online_cents is not null
        and o.split_online_confirmed_at between register_row.opened_at and closed_time
        then o.split_online_cents::numeric/100
      when o.split_online_cents is null and o.payment_method not in ('pix_loja','cartao_maquininha','dinheiro','cash')
        and o.paid_at between register_row.opened_at and closed_time
        and (o.payment_provider='infinitepay' or nullif(o.capture_method,'') is not null
          or lower(coalesce(o.payment_method,'')) like '%pix%'
          or lower(coalesce(o.payment_method,'')) like '%card%'
          or lower(coalesce(o.payment_method,'')) like '%online%') then o.total else 0 end),0),
    coalesce(sum(o.delivery_fee) filter (where o.paid_at between register_row.opened_at and closed_time),0)
  into paid_cash, paid_pix, paid_card, paid_online, paid_fees
  from public.orders o
  where o.status is distinct from 'cancelado'
    and o.payment_status is distinct from 'estornado';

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
$;


revoke all on function public.close_cash_register(uuid,numeric,text) from public,anon;
grant execute on function public.close_cash_register(uuid,numeric,text) to authenticated;
commit;
