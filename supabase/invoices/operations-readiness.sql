-- Q AUTO INVOICE: read-only operator readiness check.
-- Run as an authorized database operator, never from a public browser/client.
-- Reports aggregate counts only. Does not replay reviews, send messages, expose
-- photo paths, grant permissions, or alter existing invoice rows/functions.
-- A duplicate label is a recorded review finding, not proof of a matched record.
-- Storage check is metadata only, not a byte-integrity or restore test.
-- Old unlinked originals are investigation candidates; NEVER delete automatically.
WITH queue AS (
  SELECT i.store_id, i.status, i.received_at, p.message_id IS NOT NULL AS posted,
         r.message_id IS NOT NULL AS has_review, r.reason,
         exists(select 1 from storage.objects o where o.bucket_id='invoice-private' and o.name=i.storage_path) as original_present,
         exists(select 1 from invoice_transport.net_only_resolved_images n where n.store_id=i.store_id and n.message_id=i.message_id) as net_resolved,
         exists(select 1 from invoice_transport.gross_only_purchases g where g.store_id=i.store_id and g.message_id=i.message_id) as gross_resolved,
         exists(select 1 from invoice_transport.supplier_statements_v1 st where st.store_id=i.store_id and st.message_id=i.message_id) as statement_recorded
  FROM public.invoice_image_inbox i
  LEFT JOIN public.invoice_purchases p USING (store_id,message_id)
  LEFT JOIN invoice_transport.review r USING (store_id,message_id)
), expected_daily AS (
  SELECT store_id,delivery_date,category,count(*) AS document_count,
         sum(net_amount) AS net_amount,sum(tax_amount) AS tax_amount,sum(gross_amount) AS gross_amount
  FROM public.invoice_purchases GROUP BY 1,2,3
), daily_drift AS (
  SELECT coalesce(e.store_id,a.store_id) AS store_id
  FROM expected_daily e FULL JOIN public.invoice_purchase_daily a USING(store_id,delivery_date,category)
  WHERE ROW(e.document_count,e.net_amount,e.tax_amount,e.gross_amount)
    IS DISTINCT FROM ROW(a.document_count,a.net_amount,a.tax_amount,a.gross_amount)
), expected_monthly AS (
  SELECT store_id,date_trunc('month',delivery_date::timestamp)::date AS month,category,
         count(*) AS document_count,sum(net_amount) AS net_amount,
         sum(tax_amount) AS tax_amount,sum(gross_amount) AS gross_amount
  FROM public.invoice_purchases GROUP BY 1,2,3
), monthly_drift AS (
  SELECT coalesce(e.store_id,a.store_id) AS store_id
  FROM expected_monthly e FULL JOIN public.invoice_purchase_monthly a USING(store_id,month,category)
  WHERE ROW(e.document_count,e.net_amount,e.tax_amount,e.gross_amount)
    IS DISTINCT FROM ROW(a.document_count,a.net_amount,a.tax_amount,a.gross_amount)
), unified_daily AS (
  SELECT store_id,delivery_date AS day,count(*)::numeric documents,sum(net_amount) purchase_net,
  sum(tax_amount) known_tax,sum(gross_amount) known_gross
  FROM invoice_transport.purchase_facts GROUP BY 1,2
), unified_monthly AS (
  SELECT store_id,date_trunc('month',delivery_date::timestamp)::date AS day,count(*)::numeric documents,sum(net_amount) purchase_net,
  sum(tax_amount) known_tax,sum(gross_amount) known_gross
  FROM invoice_transport.purchase_facts GROUP BY 1,2
), unified_daily_drift AS (
  SELECT coalesce(e.store_id,a.store_id) store_id FROM unified_daily e FULL JOIN
    (SELECT * FROM invoice_transport.report_daily WHERE documents IS NOT NULL) a USING(store_id,day)
  WHERE ROW(e.documents,e.purchase_net,e.known_tax,e.known_gross) IS DISTINCT FROM
    ROW(a.documents,a.purchase_net,a.purchase_tax_known,a.purchase_gross_known)
), unified_monthly_drift AS (
  SELECT coalesce(e.store_id,a.store_id) store_id FROM unified_monthly e FULL JOIN
    (SELECT * FROM invoice_transport.report_monthly WHERE documents IS NOT NULL) a USING(store_id,day)
  WHERE ROW(e.documents,e.purchase_net,e.known_tax,e.known_gross) IS DISTINCT FROM
    ROW(a.documents,a.purchase_net,a.purchase_tax_known,a.purchase_gross_known)
), counts AS (
  SELECT store_id,count(*) AS images,
    count(*) FILTER (WHERE status='received') AS pending,
    count(*) FILTER (WHERE (status='processed' AND posted) OR (status='review' AND (net_resolved OR gross_resolved))) AS confirmed,
    count(*) FILTER (WHERE status='review' AND net_resolved) AS net_only_confirmed_images,
    count(*) FILTER (WHERE status='review' AND gross_resolved) AS gross_only_confirmed_images,
    count(*) FILTER (WHERE status='review' AND NOT net_resolved AND NOT gross_resolved AND reason='duplicate') AS duplicate_marked,
    count(*) FILTER (WHERE status='review' AND NOT net_resolved AND NOT gross_resolved AND reason IS DISTINCT FROM 'duplicate' AND NOT statement_recorded) AS needs_evidence,
    count(*) FILTER (WHERE status='review' AND statement_recorded) AS statement_recorded_images,
    count(*) FILTER (WHERE status='review' AND NOT has_review) AS review_reason_missing,
    count(*) FILTER (WHERE (status='processed') IS DISTINCT FROM posted) AS status_mismatch,
    count(*) FILTER (WHERE status='received' AND received_at < now()-interval '24 hours') AS pending_over_24h,
    count(*) FILTER (WHERE NOT original_present) AS missing_originals,
    max(received_at) AS last_received_at
  FROM queue GROUP BY store_id
)
SELECT c.*,
  (select count(*) from invoice_transport.purchase_facts p where p.store_id=c.store_id) as confirmed_documents,
  (select count(*) from storage.objects o
    where o.bucket_id='invoice-private' and split_part(o.name,'/',1)=c.store_id::text
      and o.created_at < now()-interval '24 hours'
      and not exists(select 1 from public.invoice_image_inbox i where i.store_id=c.store_id and i.storage_path=o.name)) as old_unlinked_originals,
  (select exists(select 1 from storage.buckets b where b.id='invoice-private' and b.public=false)) as private_bucket_ok,
  (select relrowsecurity from pg_class where oid='public.invoice_image_inbox'::regclass) as inbox_rls_enabled,
  round(100.0*confirmed/nullif(images,0),1) AS confirmed_image_pct,
  (SELECT count(*) FROM daily_drift d WHERE d.store_id=c.store_id) AS daily_mismatch_groups,
  (SELECT count(*) FROM monthly_drift m WHERE m.store_id=c.store_id) AS monthly_mismatch_groups,
  (SELECT count(*) FROM unified_daily_drift d WHERE d.store_id=c.store_id) AS unified_daily_mismatch_groups,
  (SELECT count(*) FROM unified_monthly_drift m WHERE m.store_id=c.store_id) AS unified_monthly_mismatch_groups
FROM counts c ORDER BY store_id;
