-- Separate operational payment notes from kitchen/order instructions.
begin;
set local lock_timeout='3s';
alter table public.orders add column payment_note text check (char_length(payment_note)<=500);
create function public.pdv_guard_payment_note() returns trigger language plpgsql set search_path='' as $$
begin
 if tg_op='UPDATE' then
  if new.payment_note is not distinct from old.payment_note then return new;end if;
  if old.paid_at is not null and current_user not in ('postgres','service_role','supabase_admin') then raise exception 'Observação de pagamento já confirmado' using errcode='42501';end if;
 elsif new.payment_note is null then return new;
 end if;
 if new.order_source is distinct from 'balcao' then raise exception 'Observação exclusiva do balcão' using errcode='22023';end if;
 if current_user not in ('postgres','service_role','supabase_admin') then
  if current_user='anon' then raise exception 'Não autorizado' using errcode='42501';end if;
  if not public.cash_can_operate() then raise exception 'Não autorizado' using errcode='42501';end if;
 end if;
 new.payment_note:=nullif(btrim(new.payment_note),'');
 return new;
end $$;
revoke all on function public.pdv_guard_payment_note() from public,anon,authenticated;
create trigger pdv_guard_payment_note before insert or update on public.orders for each row execute function public.pdv_guard_payment_note();
create function public.pdv_confirm_split_with_note(p_order uuid,p_total_cents bigint,p_first_method text,p_first_cents bigint,p_second_method text,p_cash_holder text,p_note text)
returns boolean language plpgsql security definer set search_path='' as $$
declare o public.orders%rowtype; note text:=nullif(btrim(p_note),''); ok boolean;
begin
 if not public.cash_can_operate() then raise exception 'Não autorizado' using errcode='42501';end if;
 if length(note)>500 then raise exception 'Observação muito longa' using errcode='22023';end if;
 select * into o from public.orders where id=p_order for update;
 if not found or o.order_source is distinct from 'balcao' then raise exception 'Pedido indisponível' using errcode='22023';end if;
 if o.payment_status='pago' and o.payment_note is distinct from note then raise exception 'Pagamento já registrado; atualize a comanda' using errcode='22023';end if;
 ok:=public.pdv_confirm_split_payment(p_order,p_total_cents,p_first_method,p_first_cents,p_second_method,p_cash_holder);
 if ok and o.payment_status is distinct from 'pago' then update public.orders set payment_note=note where id=p_order;end if;
 return ok;
end $$;
revoke all on function public.pdv_confirm_split_with_note(uuid,bigint,text,bigint,text,text,text) from public,anon;
grant execute on function public.pdv_confirm_split_with_note(uuid,bigint,text,bigint,text,text,text) to authenticated;
CREATE OR REPLACE FUNCTION public.claim_daylanches_print(p_owner text, p_legacy boolean)
 RETURNS jsonb
 LANGUAGE plpgsql
 SET search_path TO ''
AS $function$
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
 result:=jsonb_build_object('id',o.id,'order_number',o.order_number,'created_at',o.created_at,'customer_name',o.customer_name,'customer_phone',o.customer_phone,'delivery_type',o.delivery_type,'order_source',o.order_source,'table_number',o.table_number,'payment_method',o.payment_method,'split_summary',o.split_summary,'payment_note',o.payment_note,'payment_status',o.payment_status,'paid_at',o.paid_at,'status',o.status,'subtotal',o.subtotal,'delivery_fee',o.delivery_fee,'total',o.total,'items',o.items,'notes',concat_ws(E'\n',case when o.payment_method='split' then concat_ws(E'\n',nullif(o.notes,''),'DIVISAO SOLICITADA (confirmar na gestao): '||(select string_agg(case p->>'method' when 'pix' then 'Pix' when 'card' then 'Cartao' when 'cash' then 'Dinheiro' else 'Online' end||' R$ '||replace(to_char((p->>'amount_cents')::numeric/100,'FM999999990.00'),'.',','),' + ' order by (p->>'part_no')::integer) from jsonb_array_elements(o.split_summary) p)) else o.notes end,case when nullif(o.payment_note,'') is not null then 'OBS PAGAMENTO: '||o.payment_note end),'customer_address_text',o.customer_address_text,'location',o.location,'printed_at',o.printed_at,'printed_items_count',o.printed_items_count,'printed_items_count_before',start_at,'print_claim_id',d.claim_id,'is_addition',not first_print);
 if not first_print then
 select jsonb_set(result,'{items}',coalesce(jsonb_agg(e.value order by e.ordinality),'[]'::jsonb)) into result from jsonb_array_elements(o.items) with ordinality e where e.ordinality>start_at;
 end if;
 return jsonb_build_object('orders',jsonb_build_array(result),'review_count',review_count,'protocol',2);
end $function$;
notify pgrst,'reload schema';
commit;
