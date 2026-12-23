begin;
-- Apply after manager-report-v1 and supplier-statement-ledger-v1. No extra grants. Closing month is period end; not payment approval.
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
 )
 select p_store,p_month,statement_timestamp(),jsonb_build_object('version',1,'summary',(select summary from m),'days',d.data,
 'statement_close',jsonb_build_object('scope','period_end_month','total',st.total,'items',st.data),
 'queue',jsonb_build_object('scope','all_store_dates','received',q.received,'review_unresolved',q.review_unresolved,'duplicate_marked',q.duplicate_marked,'shortages',e.shortages,'other_exceptions',e.other_exceptions))
 from d cross join q cross join e cross join st
 on conflict(store_id,month) do update set refreshed_at=excluded.refreshed_at,payload=excluded.payload;
end $$;
revoke execute on function invoice_transport.refresh_manager_month_v1(uuid,date) from public,anon,authenticated,service_role;
create or replace function invoice_transport.refresh_manager_reports_v1(p_store uuid)
returns integer language plpgsql security invoker set search_path='' as $$
declare m date; n integer:=0;
begin
 if p_store is null or not exists(select 1 from public.stores where id=p_store) then raise exception 'invalid scope'; end if;
 for m in select month from invoice_transport.adjusted_purchase_monthly where store_id=p_store
 union select month from public.invoice_manager_report_v1 where store_id=p_store
 union select date_trunc('month',period_end)::date from invoice_transport.supplier_statements_v1 where store_id=p_store
 union select date_trunc('month',now() at time zone 'Asia/Tokyo')::date
 loop perform invoice_transport.refresh_manager_month_v1(p_store,m); n:=n+1; end loop;
 return n;
end $$;
revoke execute on function invoice_transport.refresh_manager_reports_v1(uuid) from public,anon,authenticated,service_role;
commit;
