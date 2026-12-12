-- Run only against the disposable fixture, never production.
\set ON_ERROR_STOP on
begin;
set local role anon;
insert into public.orders(id,checkout_key,order_number,total,delivery_type,items,payment_method,split_plan,paid_at,payment_status,paid_amount)
values('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaab','FIXTURE-SPLIT-1',85,'delivery','[{"id":"fixture","qty":1}]','split','[{"method":"pix","channel":"delivery","amount_cents":5000},{"method":"cash","channel":"delivery","amount_cents":3500}]',now(),'pago',85);
set constraints all immediate;
do $$
declare s jsonb;
begin
 s:=public.split_public_state('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaab');
 if s->>'payment_status'<>'pagamento_na_entrega' or jsonb_array_length(s->'parts')<>2 then raise exception 'Forged paid state accepted'; end if;
 if public.split_public_state('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa','aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaac') is not null then raise exception 'Wrong key leaked data'; end if;
 if has_function_privilege('anon','public.cash_can_operate()','EXECUTE') then raise exception 'Cash permission regression'; end if;
 if has_function_privilege('anon','public.split_confirm_manual(uuid,smallint,boolean)','EXECUTE') then raise exception 'Public confirmation allowed'; end if;
 begin
 insert into public.orders(id,checkout_key,total,delivery_type,payment_method,split_plan) values(gen_random_uuid(),gen_random_uuid(),85,'delivery','split','[{"method":"pix","channel":"delivery","amount_cents":5000},{"method":"cash","channel":"delivery","amount_cents":3400}]');
 raise exception 'Expected invalid split to fail' using errcode='P0002';
 exception when sqlstate '22023' then null; end;
end $$;
commit;
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','22222222-2222-4222-8222-222222222222',true);
do $$ begin
 if exists(select 1 from public.orders where payment_method='split') then raise exception 'Customer can view private split orders'; end if;
 begin perform public.split_confirm_manual('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',1::smallint,false);raise exception 'Customer confirmed payment' using errcode='P0002';exception when insufficient_privilege then null; end;
end $$;
commit;
insert into public.cash_closings(id,opened_at,opening_amount) values('cccccccc-cccc-4ccc-8ccc-cccccccccccc',now()-interval '1 hour',10);
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',true);
update public.orders set driver_id='dddddddd-dddd-4ddd-8ddd-dddddddddddd',driver_name='Fixture driver' where id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
select public.split_confirm_manual('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',1::smallint,false);
do $$ declare o public.orders%rowtype; begin
 select * into o from public.orders where id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
 if o.payment_status<>'parcialmente_pago' or o.paid_amount<>50 or o.paid_at is not null then raise exception 'Incorrect partial state';end if;
 begin update public.orders set payment_status='pago' where id=o.id;raise exception 'Direct payment edit allowed' using errcode='P0002';exception when insufficient_privilege then null;end;
end $$;
select public.split_confirm_manual('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',2::smallint,true);
select public.split_confirm_manual('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',2::smallint,true);
do $$ declare o public.orders%rowtype; t record; begin
 select * into o from public.orders where id='aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa';
 if o.payment_status<>'pago' or o.paid_amount<>85 then raise exception 'Incorrect final state';end if;
 select * into t from public.split_receipt_totals(now()-interval '1 day',now()+interval '1 day');
 if t.pix<>50 or t.cash<>0 or t.driver_cash_pending<>35 then raise exception 'Driver custody misclassified';end if;
end $$;
commit;
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',true);
select public.split_remit_cash('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',2::smallint);
select public.split_remit_cash('aaaaaaaa-aaaa-4aaa-8aaa-aaaaaaaaaaaa',2::smallint);
do $$ declare t record; begin select * into t from public.split_receipt_totals(now()-interval '1 day',now()+interval '1 day');if t.cash<>35 or t.driver_cash_pending<>0 or t.pix<>50 then raise exception 'Remittance misclassified';end if;end $$;
commit;
begin;
set local role authenticated;
select set_config('request.jwt.claim.sub','11111111-1111-4111-8111-111111111111',true);
select public.close_cash_register('cccccccc-cccc-4ccc-8ccc-cccccccccccc',45,null);
commit;
do $$ declare c public.cash_closings%rowtype;begin select * into c from public.cash_closings where id='cccccccc-cccc-4ccc-8ccc-cccccccccccc';if c.cash_sales_total<>35 or c.pix_sales_total<>50 or c.expected_cash_amount<>45 or c.difference_amount<>0 then raise exception 'Wrong cash closing';end if;end $$;
begin;
set local role anon;
insert into public.orders(id,checkout_key,order_number,total,delivery_type,items,payment_method,split_plan)
values('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbc','FIXTURE-SPLIT-2',85,'pickup','[{"id":"fixture","qty":1}]','split','[{"method":"online","channel":"online","amount_cents":5000},{"method":"cash","channel":"pickup","amount_cents":3500}]');
commit;
begin;
set local role service_role;
do $$ declare c jsonb;begin
 c:=public.split_claim_link('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbc');
 if c->>'amount_cents'<>'5000' then raise exception 'Full amount charged';end if;
 if (public.split_claim_link('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb','bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbc')->>'pending')<>'true' then raise exception 'Duplicate checkout claim';end if;
 perform public.split_store_link('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',(c->>'claim')::uuid,'https://buy.infinitepay.io/fixture');
 begin perform public.split_confirm_online('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',8500,'pix','fixture-nsu');raise exception 'Wrong amount accepted' using errcode='P0002';exception when raise_exception then null;end;
 perform public.split_confirm_online('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',5000,'pix','fixture-nsu');
 perform public.split_confirm_online('bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb',5000,'pix','fixture-nsu');
end $$;
commit;
do $$ declare o public.orders%rowtype; begin select * into o from public.orders where id='bbbbbbbb-bbbb-4bbb-8bbb-bbbbbbbbbbbb';if o.status<>'novo' or o.payment_status<>'parcialmente_pago' or o.paid_amount<>50 then raise exception 'Online partial confirmation broken';end if; end $$;
select 'split payment SQL regression passed' as result;
