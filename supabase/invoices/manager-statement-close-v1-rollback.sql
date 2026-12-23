-- Restore pre-statement manager snapshot functions only; no tables or source data are removed.
-- Re-run the authorized store's refresh after rollback if legacy payloads are needed.
begin;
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
 and not exists(select 1 from invoice_transport.review r where r.store_id=i.store_id and r.message_id=i.message_id and r.reason='duplicate'))::text review_unresolved,
 count(*) filter(where i.status='review' and exists(select 1 from invoice_transport.review r where r.store_id=i.store_id and r.message_id=i.message_id and r.reason='duplicate'))::text duplicate_marked
 from public.invoice_image_inbox i where i.store_id=p_store
 ), e as (
 select count(*) filter(where kind='shortage')::text shortages,count(*) filter(where kind<>'shortage')::text other_exceptions
 from invoice_transport.exception_manager_queue where store_id=p_store
 )
 select p_store,p_month,statement_timestamp(),jsonb_build_object('version',1,'summary',(select summary from m),'days',d.data,
 'queue',jsonb_build_object('scope','all_store_dates','received',q.received,'review_unresolved',q.review_unresolved,'duplicate_marked',q.duplicate_marked,'shortages',e.shortages,'other_exceptions',e.other_exceptions))
 from d cross join q cross join e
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
 union select date_trunc('month',now() at time zone 'Asia/Tokyo')::date
 loop perform invoice_transport.refresh_manager_month_v1(p_store,m); n:=n+1; end loop;
 return n;
end $$;
revoke execute on function invoice_transport.refresh_manager_reports_v1(uuid) from public,anon,authenticated,service_role;
commit;
