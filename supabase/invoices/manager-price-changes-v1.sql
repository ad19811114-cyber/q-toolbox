-- Requires manager-statement-close-v1 and purchase-intelligence-v1.
-- Same private operator refresh and existing RLS; never expose raw views.
create or replace function invoice_transport.refresh_manager_month_v1(p_store uuid,p_month date)
returns void language plpgsql security invoker set search_path='' as $$
begin
 if p_store is null or p_month is null or extract(day from p_month)<>1 or
 not exists(select 1 from public.stores where id=p_store) then raise exception 'invalid scope'; end if;
 insert into public.invoice_manager_report_v1(store_id,month,refreshed_at,payload)
 with m as (
 select jsonb_build_object('purchase_documents',purchase_documents::text,'return_documents',return_documents::text,
 'net_known',net_known::text,'tax_known',tax_known::text,'gross_known',gross_known::text,
 'net_complete',net_complete,'tax_complete',tax_complete,'gross_complete',gross_complete) summary
 from invoice_transport.adjusted_purchase_monthly where store_id=p_store and month=p_month
 ), d as (
 select coalesce(jsonb_agg(jsonb_build_object('day',day,'purchase_documents',purchase_documents::text,'return_documents',return_documents::text,
 'net_known',net_known::text,'tax_known',tax_known::text,'gross_known',gross_known::text,
 'net_complete',net_complete,'tax_complete',tax_complete,'gross_complete',gross_complete) order by day),'[]'::jsonb) data
 from invoice_transport.adjusted_purchase_daily where store_id=p_store and day>=p_month and day<(p_month+interval '1 month')::date
 ), q as (
 select count(*) filter(where i.status='received')::text received,
 count(*) filter(where i.status='review' and not exists(select 1 from invoice_transport.purchase_facts f where f.store_id=i.store_id and f.message_id=i.message_id)
 and not exists(select 1 from invoice_transport.adjustment_facts a where a.store_id=i.store_id and a.message_id=i.message_id)
 and not exists(select 1 from invoice_transport.supplier_statements_v1 st where st.store_id=i.store_id and st.message_id=i.message_id)
 and not exists(select 1 from invoice_transport.review r where r.store_id=i.store_id and r.message_id=i.message_id and r.reason='duplicate'))::text review_unresolved,
 count(*) filter(where i.status='review' and exists(select 1 from invoice_transport.review r where r.store_id=i.store_id and r.message_id=i.message_id and r.reason='duplicate'))::text duplicate_marked
 from public.invoice_image_inbox i where i.store_id=p_store
 ), e as (
 select count(*) filter(where kind='shortage')::text shortages,count(*) filter(where kind<>'shortage')::text other_exceptions
 from invoice_transport.exception_manager_queue where store_id=p_store
 ), st_rows as (
 select vendor,document_number,issue_day,period_start,period_end,basis,statement_amount,known_adjusted,difference,
 purchase_documents,verified_credit_documents,unknown_amount_documents,pending_exceptions,duplicate_or_missing_number_groups,
 unresolved_images,review_status
 from invoice_transport.supplier_statement_reconciliation_v1
 where store_id=p_store and period_end>=p_month and period_end<(p_month+interval '1 month')::date
 ), st as (
 select (select count(*)::text from st_rows) total,
 coalesce(jsonb_agg(jsonb_build_object('vendor',vendor,'document_number',document_number,'issue_day',issue_day,
 'period_start',period_start,'period_end',period_end,'basis',basis,'statement_amount',statement_amount::text,
 'known_adjusted',known_adjusted::text,'difference',difference::text,'purchase_documents',purchase_documents::text,
 'verified_credit_documents',verified_credit_documents::text,'unknown_amount_documents',unknown_amount_documents::text,
 'pending_exceptions',pending_exceptions::text,'duplicate_or_missing_number_groups',duplicate_or_missing_number_groups::text,
 'unresolved_images',unresolved_images::text,'review_status',review_status,'not_payment_approval',true)
 order by period_end,vendor,issue_day,document_number),'[]'::jsonb) data
 from (select * from st_rows order by period_end,vendor,issue_day,document_number limit 200) limited
 ), pc_rows as (
 select vendor,product_code,product_name,unit,price_basis,tax_rate,prior_date,delivery_date,
 previous_price,current_price,price_delta,change_pct,observations
 from invoice_transport.purchase_price_changes_v1
 where store_id=p_store and delivery_date>=p_month and delivery_date<(p_month+interval '1 month')::date
 ), pc_counts as (
 select count(*)::text total,count(*) filter(where price_delta>0)::text increases,
 count(*) filter(where price_delta<0)::text decreases from pc_rows
 ), pc as (
 select coalesce(jsonb_agg(jsonb_build_object('vendor',vendor,'product_code',product_code,
 'product_name',product_name,'unit',unit,'price_basis',price_basis,'tax_rate',tax_rate,
 'prior_date',prior_date,'delivery_date',delivery_date,'previous_price',previous_price::text,
 'current_price',current_price::text,'price_delta',price_delta::text,'change_pct',change_pct::text,
 'observations',observations::text)
 order by (price_delta>0) desc,abs(change_pct) desc,delivery_date desc,vendor,product_code,product_name,unit,price_basis,tax_rate),'[]'::jsonb) data
 from (select * from pc_rows order by (price_delta>0) desc,abs(change_pct) desc,delivery_date desc,vendor,product_code,product_name,unit,price_basis,tax_rate limit 200) limited
 )
 select p_store,p_month,statement_timestamp(),jsonb_build_object('version',1,'summary',(select summary from m),'days',d.data,
 'statement_close',jsonb_build_object('scope','period_end_month','total',st.total,'items',st.data),
 'price_changes',jsonb_build_object('scope','delivery_month','total',pc_counts.total,'increases',pc_counts.increases,'decreases',pc_counts.decreases,'items',pc.data),
 'queue',jsonb_build_object('scope','all_store_dates','received',q.received,'review_unresolved',q.review_unresolved,'duplicate_marked',q.duplicate_marked,'shortages',e.shortages,'other_exceptions',e.other_exceptions))
 from d cross join q cross join e cross join st cross join pc_counts cross join pc
 on conflict(store_id,month) do update set refreshed_at=excluded.refreshed_at,payload=excluded.payload;
end $$;
revoke execute on function invoice_transport.refresh_manager_month_v1(uuid,date) from public,anon,authenticated,service_role;
