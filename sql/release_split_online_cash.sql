-- Allow existing manual plans and the fixed online + cash flow.
begin;
alter table public.orders drop constraint split_release_manual_only;
alter table public.orders add constraint split_release_online_cash check (
 payment_method is distinct from 'split' or
 (split_plan is not null and (
  (coalesce(split_plan->0->>'channel' in ('delivery','pickup'),false) and coalesce(split_plan->1->>'channel' in ('delivery','pickup'),false))
  or
  (coalesce(split_plan->0->>'channel'='online',false) and coalesce(split_plan->0->>'method'='online',false) and coalesce(split_plan->1->>'method'='cash',false) and coalesce(split_plan->1->>'channel' in ('delivery','pickup'),false))
 ))
);
notify pgrst,'reload schema';
commit;
