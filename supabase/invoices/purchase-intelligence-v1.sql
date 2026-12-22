-- Q AUTO INVOICE: read-only purchase reconciliation and unit-price evidence.
-- Private admin-only objects; no changes to existing purchase rows or reporting views.
create view invoice_transport.purchase_price_observations_v1 with (security_invoker=true) as
with docs as (
 select f.*, p.line_items from invoice_transport.purchase_facts f
 join public.invoice_purchases p using (store_id,message_id,delivery_date,document_number)
 where f.basis='full'
 union all
 select f.*, p.line_items from invoice_transport.purchase_facts f
 join invoice_transport.net_only_active p using (store_id,message_id,delivery_date,document_number)
 where f.basis='net_only' and f.vendor=p.vendor
 union all
 select f.*, p.line_items from invoice_transport.purchase_facts f
 join invoice_transport.gross_only_active p using (store_id,message_id,delivery_date,document_number)
 where f.basis='gross_only' and f.vendor=p.vendor
), qualified as (
 select d.*, case when d.basis='gross_only' then 'gross' else 'net' end as price_basis
 from docs d
 cross join lateral (
  select sum(case when jsonb_typeof(x->(case when d.basis='full' then 'amount' else 'printed_amount' end))='number'
    then (x->>(case when d.basis='full' then 'amount' else 'printed_amount' end))::numeric end) as amount_sum,
    count(*) filter(where jsonb_typeof(x->(case when d.basis='full' then 'amount' else 'printed_amount' end)) is distinct from 'number') as missing
  from jsonb_array_elements(d.line_items) x
 ) t
 where t.missing=0 and t.amount_sum=case when d.basis='gross_only' then d.gross_amount else d.net_amount end
), unpacked as (
 select d.store_id,d.vendor,d.delivery_date,d.message_id,d.document_number,d.price_basis,l.ordinality as line_number,
 trim(coalesce(l.item->>'code','')) as product_code, trim(l.item->>'name') as product_name,
 trim(l.item->>'unit') as unit,coalesce(l.item->>'rate','unknown') as tax_rate,
 case when jsonb_typeof(l.item->'quantity')='number' then (l.item->>'quantity')::numeric end as quantity,
 case when jsonb_typeof(l.item->(case when d.basis='gross_only' then 'printed_unit_price' else 'unit_price' end))='number'
 then (l.item->>(case when d.basis='gross_only' then 'printed_unit_price' else 'unit_price' end))::numeric end as unit_price,
 case when jsonb_typeof(l.item->(case when d.basis='full' then 'amount' else 'printed_amount' end))='number'
 then (l.item->>(case when d.basis='full' then 'amount' else 'printed_amount' end))::numeric end as line_amount
 from qualified d cross join lateral jsonb_array_elements(d.line_items) with ordinality l(item,ordinality)
)
select * from unpacked where product_name<>'' and unit<>'' and quantity>0 and unit_price>0
 and line_amount=quantity*unit_price;
revoke all on invoice_transport.purchase_price_observations_v1 from public,anon,authenticated,service_role;

create view invoice_transport.purchase_price_changes_v1 with (security_invoker=true) as
with per_day as (
 select store_id,vendor,product_code,product_name,unit,price_basis,tax_rate,delivery_date,
 min(unit_price) min_price,max(unit_price) max_price,count(*) observations,
 array_agg(distinct document_number order by document_number) document_numbers
 from invoice_transport.purchase_price_observations_v1
 group by store_id,vendor,product_code,product_name,unit,price_basis,tax_rate,delivery_date
), ordered as (
 select *,lag(delivery_date) over w prior_date,lag(min_price) over w prior_min,
 lag(max_price) over w prior_max,lag(document_numbers) over w prior_documents
 from per_day
 window w as (partition by store_id,vendor,product_code,product_name,unit,price_basis,tax_rate order by delivery_date)
)
select store_id,vendor,product_code,product_name,unit,price_basis,tax_rate,
 prior_date,delivery_date,prior_min previous_price,min_price current_price,
 min_price-prior_min price_delta,round(100*(min_price-prior_min)/nullif(prior_min,0),2) change_pct,
 prior_documents,document_numbers,observations
from ordered where min_price=max_price and prior_min=prior_max and min_price<>prior_min;
revoke all on invoice_transport.purchase_price_changes_v1 from public,anon,authenticated,service_role;

create function invoice_transport.reconcile_supplier_statement_v1(
 p_store uuid,p_vendor text,p_start date,p_end date,p_basis text,p_statement_amount bigint
) returns jsonb language plpgsql stable security invoker set search_path=pg_catalog as $$
declare result jsonb;
begin
 if p_store is null or p_vendor is null or trim(p_vendor)='' or p_start is null or p_end is null
 or p_end<p_start or p_end-p_start>366 or p_basis is null or p_basis not in ('net','gross')
 or p_statement_amount is null or p_statement_amount<0 then
  raise exception 'Invalid statement parameters (explicit vendor, inclusive dates, net/gross and nonnegative current-period amount required)';
 end if;
 with purchase as (
  select f.document_number,f.delivery_date,case when p_basis='net' then f.net_amount else f.gross_amount end amount
  from invoice_transport.purchase_facts f
  where f.store_id=p_store and f.vendor=p_vendor and f.delivery_date between p_start and p_end
 ), credits as (
  select case when p_basis='net' then a.net_delta else a.gross_delta end amount
  from invoice_transport.adjustment_facts a
  where a.store_id=p_store and coalesce(
   (select min(b.canonical_vendor) from invoice_transport.net_only_vendor_basis b
     where b.store_id=a.store_id and b.observed_vendor=a.vendor having count(distinct b.canonical_vendor)=1),
   case when a.vendor='ASKUL' then 'アスクル' else a.vendor end)=p_vendor
   and a.delivery_date between p_start and p_end
 ), totals as (
  select (select count(*) from purchase) purchases,(select count(*) from credits) credits,
  (select count(*) from purchase where amount is null)+(select count(*) from credits where amount is null) unknown_amounts,
  coalesce((select sum(amount) from purchase),0) known_purchases,
  coalesce((select sum(amount) from credits),0) known_credit_delta,
  (select count(*) from (select delivery_date,document_number from purchase group by 1,2 having count(*)>1 or nullif(trim(document_number),'') is null) d) duplicate_or_missing_number_groups,
  (select count(*) from invoice_transport.document_exceptions e where e.store_id=p_store
   and e.state in ('review','notice_ready')
   and (e.vendor is null or coalesce((select min(b.canonical_vendor) from invoice_transport.net_only_vendor_basis b where b.store_id=e.store_id and b.observed_vendor=e.vendor having count(distinct b.canonical_vendor)=1),case when e.vendor='ASKUL' then 'アスクル' else e.vendor end)=p_vendor)
   and (e.event_day is null or e.event_day between p_start and p_end or e.original_delivery_date between p_start and p_end)) pending_exceptions,
  (select count(*) from public.invoice_image_inbox i where i.store_id=p_store and i.status<>'processed'
    and not exists(select 1 from invoice_transport.purchase_facts f where f.store_id=i.store_id and f.message_id=i.message_id)
    and not exists(select 1 from invoice_transport.adjustment_facts a where a.store_id=i.store_id and a.message_id=i.message_id)) unresolved_store_images
 ), calculated as (
  select *,known_purchases+known_credit_delta known_adjusted,
   case when unknown_amounts=0 and purchases>0 then p_statement_amount-known_purchases-known_credit_delta end difference
  from totals
 )
 select jsonb_build_object('store_id',p_store,'vendor',p_vendor,'period_start',p_start,'period_end',p_end,'basis',p_basis,
 'statement_amount',p_statement_amount,'purchase_documents',purchases,'verified_credit_documents',credits,
 'unknown_amount_documents',unknown_amounts,'known_purchases',known_purchases,'known_credit_delta',known_credit_delta,
 'known_adjusted',known_adjusted,'difference',difference,'duplicate_or_missing_number_groups',duplicate_or_missing_number_groups,
 'pending_exceptions',pending_exceptions,'unresolved_store_images',unresolved_store_images,
 'status',case when purchases=0 then 'no_purchase_records' when unknown_amounts>0 then 'incomplete_basis'
   when duplicate_or_missing_number_groups>0 or pending_exceptions>0 then 'needs_review'
   when difference=0 then 'amount_match_candidate' else 'difference_candidate' end,
 'not_payment_approval',true)
 into result from calculated;
 return result;
end $$;
revoke all on function invoice_transport.reconcile_supplier_statement_v1(uuid,text,date,date,text,bigint) from public,anon,authenticated,service_role;
