-- Apply after gross-only-lane.sql. Owner-only; do not expose invoice_transport through Data API.
-- purchase_net and *_known are known subtotals; never add any lane again.
-- purchase_net_complete=false indicates a gross-only document; purchase_pct is then NULL.
create or replace view invoice_transport.report_daily with (security_invoker=true) as
with p as (
 select store_id,delivery_date as day,count(*)::numeric documents,sum(net_amount) purchase_net,
 sum(tax_amount) purchase_tax_known,sum(gross_amount) purchase_gross_known,
 count(*) filter(where basis='net_only')::numeric net_only_documents,
 coalesce(sum(net_amount) filter(where basis='net_only'),0)::numeric net_only_amount,
 count(*) filter(where basis='gross_only')::numeric gross_only_documents,
 coalesce(sum(gross_amount) filter(where basis='gross_only'),0)::numeric gross_only_amount,
 count(*) filter(where basis='full')::numeric gross_confirmed_documents
 from invoice_transport.purchase_facts group by store_id,delivery_date
),s as (
 select store_id,business_date as day,sum(sales_net) sales_net,count(sales_net) sales_days from public.sales_daily group by store_id,business_date
),q as (
 select r.store_id,r.delivery_date as day,
 count(*) filter(where r.reason<>'duplicate') review_images,count(*) filter(where r.reason='duplicate') duplicates
 from invoice_transport.review r join public.invoice_image_inbox i using(store_id,message_id)
 where i.status='review' and not exists(select 1 from invoice_transport.net_only_resolved_images n where n.store_id=r.store_id and n.message_id=r.message_id)
 and not exists(select 1 from invoice_transport.gross_only_purchases g where g.store_id=r.store_id and g.message_id=r.message_id)
 group by r.store_id,r.delivery_date
)
select store_id,day,s.sales_net,s.sales_days,p.documents,p.purchase_net,
 case when p.net_only_documents=0 and p.gross_only_documents=0 then p.purchase_tax_known end purchase_tax,
 case when p.net_only_documents=0 then p.purchase_gross_known end purchase_gross,
 case when p.gross_only_documents=0 then round(100*p.purchase_net/nullif(s.sales_net,0),2) end purchase_pct,
 coalesce(q.review_images,0::bigint) review_images,coalesce(q.duplicates,0::bigint) duplicates,
 p.gross_confirmed_documents,p.net_only_documents,p.net_only_amount,p.purchase_tax_known,p.purchase_gross_known,
 p.gross_only_documents,p.gross_only_amount,
 case when p.documents is not null then p.gross_only_documents=0 end purchase_net_complete
from s full join p using(store_id,day) full join q using(store_id,day);
revoke all on invoice_transport.report_daily from public,anon,authenticated,service_role;

create or replace view invoice_transport.report_monthly with (security_invoker=true) as
with p as (
 select store_id,date_trunc('month',delivery_date::timestamp)::date as day,count(*)::numeric documents,sum(net_amount) purchase_net,
 sum(tax_amount) purchase_tax_known,sum(gross_amount) purchase_gross_known,
 count(*) filter(where basis='net_only')::numeric net_only_documents,
 coalesce(sum(net_amount) filter(where basis='net_only'),0)::numeric net_only_amount,
 count(*) filter(where basis='gross_only')::numeric gross_only_documents,
 coalesce(sum(gross_amount) filter(where basis='gross_only'),0)::numeric gross_only_amount,
 count(*) filter(where basis='full')::numeric gross_confirmed_documents
 from invoice_transport.purchase_facts group by store_id,date_trunc('month',delivery_date::timestamp)::date
),s as (
 select store_id,date_trunc('month',business_date::timestamp)::date as day,sum(sales_net) sales_net,count(sales_net) sales_days from public.sales_daily group by store_id,date_trunc('month',business_date::timestamp)::date
),q as (
 select r.store_id,date_trunc('month',r.delivery_date::timestamp)::date as day,
 count(*) filter(where r.reason<>'duplicate') review_images,count(*) filter(where r.reason='duplicate') duplicates
 from invoice_transport.review r join public.invoice_image_inbox i using(store_id,message_id)
 where i.status='review' and not exists(select 1 from invoice_transport.net_only_resolved_images n where n.store_id=r.store_id and n.message_id=r.message_id)
 and not exists(select 1 from invoice_transport.gross_only_purchases g where g.store_id=r.store_id and g.message_id=r.message_id)
 group by r.store_id,date_trunc('month',r.delivery_date::timestamp)::date
)
select store_id,day,s.sales_net,s.sales_days,p.documents,p.purchase_net,
 case when p.net_only_documents=0 and p.gross_only_documents=0 then p.purchase_tax_known end purchase_tax,
 case when p.net_only_documents=0 then p.purchase_gross_known end purchase_gross,
 case when p.gross_only_documents=0 then round(100*p.purchase_net/nullif(s.sales_net,0),2) end purchase_pct,
 coalesce(q.review_images,0::bigint) review_images,coalesce(q.duplicates,0::bigint) duplicates,
 p.gross_confirmed_documents,p.net_only_documents,p.net_only_amount,p.purchase_tax_known,p.purchase_gross_known,
 p.gross_only_documents,p.gross_only_amount,
 case when p.documents is not null then p.gross_only_documents=0 end purchase_net_complete
from s full join p using(store_id,day) full join q using(store_id,day);
revoke all on invoice_transport.report_monthly from public,anon,authenticated,service_role;

comment on column invoice_transport.report_daily.purchase_net is 'Known net subtotal. See purchase_net_complete; NULL if no known net.';
comment on column invoice_transport.report_daily.purchase_tax is 'Complete tax total; NULL if any net-only or gross-only document.';
comment on column invoice_transport.report_daily.purchase_gross is 'Complete gross total; NULL if any net-only document.';
comment on column invoice_transport.report_daily.purchase_gross_known is 'Known gross subtotal including gross-only documents; not necessarily complete.';
comment on column invoice_transport.report_monthly.purchase_net is 'Known net subtotal. See purchase_net_complete; NULL if no known net.';
comment on column invoice_transport.report_monthly.purchase_tax is 'Complete tax total; NULL if any net-only or gross-only document.';
comment on column invoice_transport.report_monthly.purchase_gross is 'Complete gross total; NULL if any net-only document.';
comment on column invoice_transport.report_monthly.purchase_gross_known is 'Known gross subtotal including gross-only documents; not necessarily complete.';
