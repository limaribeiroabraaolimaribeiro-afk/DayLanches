-- Run only against disposable PostgreSQL after the online split migrations.
\set ON_ERROR_STOP on
insert into public.cash_closings(id,opened_at,opening_amount,status) values('77777777-7777-4777-8777-777777777777',clock_timestamp()-interval '1 minute',10,'aberto');
insert into public.orders(id,order_number,order_source,delivery_type,table_number,total,subtotal,payment_method,payment_status,status,items) values
('88888888-8888-4888-8888-888888888881','PDV-FIXTURE-1','balcao','balcao',91,85,85,'a_definir','pendente','novo','[]'),
('88888888-8888-4888-8888-888888888882','PDV-FIXTURE-2','balcao','delivery',null,60,60,'dinheiro','pendente','novo','[]'),
('88888888-8888-4888-8888-888888888883','PDV-FIXTURE-3','site','delivery',null,60,60,'dinheiro','pendente','novo','[]');
update public.orders set driver_id='99999999-9999-4999-8999-999999999999' where id='88888888-8888-4888-8888-888888888882';
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',true);
do $$begin
 begin perform public.pdv_confirm_split_payment('88888888-8888-4888-8888-888888888881',8500,'pix',5000,'cash','store');raise exception 'Customer confirmed' using errcode='P0002';exception when insufficient_privilege then null;end;
end$$;
commit;
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',true);
do $$begin
 begin perform public.pdv_confirm_split_payment('88888888-8888-4888-8888-888888888881',8400,'pix',5000,'cash','store');raise exception 'Stale total accepted' using errcode='P0002';exception when sqlstate '22023' then null;end;
 begin perform public.pdv_confirm_split_payment('88888888-8888-4888-8888-888888888881',8500,'pix',5000,'pix','store');raise exception 'Same method accepted' using errcode='P0002';exception when sqlstate '22023' then null;end;
 begin perform public.pdv_confirm_split_payment('88888888-8888-4888-8888-888888888881',8500,'pix',8500,'cash','store');raise exception 'Zero second part accepted' using errcode='P0002';exception when sqlstate '22023' then null;end;
 begin perform public.pdv_confirm_split_payment('88888888-8888-4888-8888-888888888883',6000,'pix',3000,'cash','store');raise exception 'Site order converted' using errcode='P0002';exception when sqlstate '22023' then null;end;
end$$;
select public.pdv_confirm_split_payment('88888888-8888-4888-8888-888888888881',8500,'pix',5000,'cash','store');
select public.pdv_confirm_split_payment('88888888-8888-4888-8888-888888888881',8500,'pix',5000,'cash','store');
select public.pdv_confirm_split_payment('88888888-8888-4888-8888-888888888882',6000,'card',3000,'cash','driver');
do $$declare o public.orders%rowtype;t record;begin
 select * into o from public.orders where id='88888888-8888-4888-8888-888888888881';
 if o.payment_status<>'pago' or o.paid_amount<>85 or jsonb_array_length(o.split_summary)<>2 or o.paid_by_user_id is null then raise exception 'Table not settled';end if;
 begin update public.orders set total=95 where id=o.id;raise exception 'Paid table edited' using errcode='P0002';exception when sqlstate '22023' or insufficient_privilege then null;end;
 select * into t from public.split_receipt_totals(clock_timestamp()-interval '1 minute',clock_timestamp()+interval '1 minute');
 if t.cash<>35 or t.pix<>50 or t.card<>30 or t.driver_cash_pending<>30 then raise exception 'Incorrect allocation: %',t;end if;
end$$;
commit;
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',true);
select public.close_cash_register('77777777-7777-4777-8777-777777777777',45,null);
commit;
do $$declare c public.cash_closings%rowtype;begin
 select * into c from public.cash_closings where id='77777777-7777-4777-8777-777777777777';
 if c.cash_sales_total<>35 or c.pix_sales_total<>50 or c.card_sales_total<>30 or c.expected_cash_amount<>45 or c.difference_amount<>0 then raise exception 'Wrong register closing';end if;
end$$;
select 'PDV split payment regression passed' as result;

-- Staff-created delivery: allocation is pending, never automatically received.
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',true);
insert into public.orders(id,order_number,order_source,delivery_type,total,subtotal,payment_method,payment_status,status,items,checkout_key,split_plan)
values('88888888-8888-4888-8888-888888888884','PDV-FIXTURE-4','balcao','delivery',68.90,68.90,'split','pago','novo','[]',gen_random_uuid(),'[{"method":"pix","channel":"delivery","amount_cents":4000},{"method":"cash","channel":"delivery","amount_cents":2890}]');
do $$ declare o public.orders%rowtype;begin
 select * into o from public.orders where id='88888888-8888-4888-8888-888888888884';
 if o.payment_status<>'pagamento_na_entrega' or o.paid_amount<>0 or o.paid_at is not null or jsonb_array_length(o.split_summary)<>2 or o.created_by_user_id is distinct from auth.uid() then raise exception 'Pending delivery invalid';end if;
end$$;
commit;
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',true);
do $$begin
 begin
 insert into public.orders(id,order_number,order_source,delivery_type,total,subtotal,payment_method,payment_status,status,items,checkout_key,split_plan)
 values(gen_random_uuid(),'PDV-FIXTURE-DENY','balcao','delivery',68.90,68.90,'split','pago','novo','[]',gen_random_uuid(),'[{"method":"pix","channel":"delivery","amount_cents":4000},{"method":"cash","channel":"delivery","amount_cents":2890}]');
 raise exception 'Customer created PDV split' using errcode='P0002';exception when insufficient_privilege then null;end;
end$$;
rollback;
