-- Q AUTO INVOICE: read-only operator readiness check.
-- Run as an authorized database operator, never from a public browser/client.
-- Reports aggregate counts only. Does not replay reviews, send messages, expose
-- photo paths, grant permissions, or alter existing invoice rows/functions.
-- A duplicate label is a recorded review finding, not proof of a matched record.
WITH queue AS (
  SELECT i.store_id, i.status, i.received_at, p.message_id IS NOT NULL AS posted,
         r.message_id IS NOT NULL AS has_review, r.reason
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
), counts AS (
  SELECT store_id,count(*) AS images,
    count(*) FILTER (WHERE status='received') AS pending,
    count(*) FILTER (WHERE status='processed' AND posted) AS confirmed,
    count(*) FILTER (WHERE status='review' AND reason='duplicate') AS duplicate_marked,
    count(*) FILTER (WHERE status='review' AND reason IS DISTINCT FROM 'duplicate') AS needs_evidence,
    count(*) FILTER (WHERE status='review' AND NOT has_review) AS review_reason_missing,
    count(*) FILTER (WHERE (status='processed') IS DISTINCT FROM posted) AS status_mismatch,
    count(*) FILTER (WHERE status='received' AND received_at < now()-interval '24 hours') AS pending_over_24h,
    max(received_at) AS last_received_at
  FROM queue GROUP BY store_id
)
SELECT c.*,round(100.0*confirmed/nullif(images,0),1) AS confirmed_image_pct,
  (SELECT count(*) FROM daily_drift d WHERE d.store_id=c.store_id) AS daily_mismatch_groups,
  (SELECT count(*) FROM monthly_drift m WHERE m.store_id=c.store_id) AS monthly_mismatch_groups
FROM counts c ORDER BY store_id;
