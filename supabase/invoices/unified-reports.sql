-- Run after verified-purchases.sql, net-only-lane.sql and net-only-multi-documents.sql.
-- Owner-only reporting; do not expose invoice_transport through the Data API.
-- The existing first 11 columns keep their order/types. purchase_net includes all
-- deduplicated confirmed documents; purchase_tax and purchase_gross are NULL if
-- any net-only document lacks tax evidence. *_known are confirmed subtotals only.
-- Review counts track unresolved images, not tax-pending confirmed documents.
create or replace view invoice_transport.report_daily with (security_invoker=true) as
WITH purchase_rows AS (
  SELECT store_id, delivery_date AS day, document_count::numeric AS documents,
         net_amount::numeric AS net_amount, tax_amount::numeric AS known_tax,
         gross_amount::numeric AS known_gross, 0::numeric AS net_only_documents,
         0::numeric AS net_only_amount
  FROM public.invoice_purchase_daily
  UNION ALL
  SELECT store_id, delivery_date AS day, 1::numeric, net_amount::numeric,
         NULL::numeric, NULL::numeric, 1::numeric, net_amount::numeric
  FROM invoice_transport.net_only_active
), p AS (
  SELECT store_id, day, sum(documents) AS documents, sum(net_amount) AS purchase_net,
         sum(known_tax) AS purchase_tax_known, sum(known_gross) AS purchase_gross_known,
         sum(net_only_documents) AS net_only_documents, sum(net_only_amount) AS net_only_amount
  FROM purchase_rows GROUP BY store_id, day
), s AS (
  SELECT store_id, business_date AS day, sum(sales_net) AS sales_net, count(sales_net) AS sales_days
  FROM public.sales_daily GROUP BY 1, 2
), q AS (
  SELECT r.store_id, r.delivery_date AS day,
         count(*) FILTER (WHERE r.reason <> 'duplicate') AS review_images,
         count(*) FILTER (WHERE r.reason = 'duplicate') AS duplicates
  FROM invoice_transport.review r
  JOIN public.invoice_image_inbox i USING (store_id, message_id)
  WHERE i.status = 'review'
    AND NOT EXISTS (
      SELECT 1 FROM invoice_transport.net_only_resolved_images n
      WHERE n.store_id = r.store_id AND n.message_id = r.message_id
    )
  GROUP BY 1, 2
)
SELECT store_id, day, sales_net, sales_days, documents, purchase_net,
       CASE WHEN net_only_documents = 0 THEN purchase_tax_known END AS purchase_tax,
       CASE WHEN net_only_documents = 0 THEN purchase_gross_known END AS purchase_gross,
       round(100 * purchase_net / NULLIF(sales_net, 0), 2) AS purchase_pct,
       coalesce(review_images, 0::bigint) AS review_images,
       coalesce(duplicates, 0::bigint) AS duplicates,
       documents - net_only_documents AS gross_confirmed_documents,
       net_only_documents, net_only_amount, purchase_tax_known, purchase_gross_known
FROM s FULL JOIN p USING (store_id, day) FULL JOIN q USING (store_id, day);

create or replace view invoice_transport.report_monthly with (security_invoker=true) as
WITH purchase_rows AS (
  SELECT store_id, date_trunc('month', delivery_date::timestamp)::date AS day, document_count::numeric AS documents,
         net_amount::numeric AS net_amount, tax_amount::numeric AS known_tax,
         gross_amount::numeric AS known_gross, 0::numeric AS net_only_documents,
         0::numeric AS net_only_amount
  FROM public.invoice_purchase_daily
  UNION ALL
  SELECT store_id, date_trunc('month', delivery_date::timestamp)::date AS day, 1::numeric, net_amount::numeric,
         NULL::numeric, NULL::numeric, 1::numeric, net_amount::numeric
  FROM invoice_transport.net_only_active
), p AS (
  SELECT store_id, day, sum(documents) AS documents, sum(net_amount) AS purchase_net,
         sum(known_tax) AS purchase_tax_known, sum(known_gross) AS purchase_gross_known,
         sum(net_only_documents) AS net_only_documents, sum(net_only_amount) AS net_only_amount
  FROM purchase_rows GROUP BY store_id, day
), s AS (
  SELECT store_id, date_trunc('month', business_date::timestamp)::date AS day, sum(sales_net) AS sales_net, count(sales_net) AS sales_days
  FROM public.sales_daily GROUP BY 1, 2
), q AS (
  SELECT r.store_id, date_trunc('month', r.delivery_date::timestamp)::date AS day,
         count(*) FILTER (WHERE r.reason <> 'duplicate') AS review_images,
         count(*) FILTER (WHERE r.reason = 'duplicate') AS duplicates
  FROM invoice_transport.review r
  JOIN public.invoice_image_inbox i USING (store_id, message_id)
  WHERE i.status = 'review'
    AND NOT EXISTS (
      SELECT 1 FROM invoice_transport.net_only_resolved_images n
      WHERE n.store_id = r.store_id AND n.message_id = r.message_id
    )
  GROUP BY 1, 2
)
SELECT store_id, day, sales_net, sales_days, documents, purchase_net,
       CASE WHEN net_only_documents = 0 THEN purchase_tax_known END AS purchase_tax,
       CASE WHEN net_only_documents = 0 THEN purchase_gross_known END AS purchase_gross,
       round(100 * purchase_net / NULLIF(sales_net, 0), 2) AS purchase_pct,
       coalesce(review_images, 0::bigint) AS review_images,
       coalesce(duplicates, 0::bigint) AS duplicates,
       documents - net_only_documents AS gross_confirmed_documents,
       net_only_documents, net_only_amount, purchase_tax_known, purchase_gross_known
FROM s FULL JOIN p USING (store_id, day) FULL JOIN q USING (store_id, day);

revoke all on invoice_transport.report_daily, invoice_transport.report_monthly
from public, anon, authenticated, service_role;

comment on column invoice_transport.report_daily.purchase_tax is 'Complete tax total; NULL when any confirmed document awaits tax.';
comment on column invoice_transport.report_daily.purchase_gross is 'Complete gross total; NULL when any confirmed document awaits tax.';
comment on column invoice_transport.report_daily.purchase_tax_known is 'Sum for documents with verified tax; partial subtotal only.';
comment on column invoice_transport.report_daily.purchase_gross_known is 'Sum for documents with verified gross; partial subtotal only.';
comment on column invoice_transport.report_monthly.purchase_tax is 'Complete tax total; NULL when any confirmed document awaits tax.';
comment on column invoice_transport.report_monthly.purchase_gross is 'Complete gross total; NULL when any confirmed document awaits tax.';
comment on column invoice_transport.report_monthly.purchase_tax_known is 'Sum for documents with verified tax; partial subtotal only.';
comment on column invoice_transport.report_monthly.purchase_gross_known is 'Sum for documents with verified gross; partial subtotal only.';

-- Transactional verification: independently aggregate raw confirmed records.
do $check$
begin
 if exists (
   with expected as (
     select store_id, delivery_date as day, count(*)::numeric as documents,
            sum(net_amount) as purchase_net
     from (
       select store_id, delivery_date, net_amount from public.invoice_purchases
       union all
       select store_id, delivery_date, net_amount from invoice_transport.net_only_active
     ) x group by 1,2
   )
   select 1 from expected e full join
     (select store_id, day, documents, purchase_net from invoice_transport.report_daily where documents is not null) r
     using(store_id,day)
   where e.documents is distinct from r.documents or e.purchase_net is distinct from r.purchase_net
 ) then raise exception 'daily confirmed totals mismatch'; end if;
 if exists (
   with expected as (
     select store_id, date_trunc('month', delivery_date::timestamp)::date as day,
            count(*)::numeric as documents, sum(net_amount) as purchase_net
     from (
       select store_id, delivery_date, net_amount from public.invoice_purchases
       union all
       select store_id, delivery_date, net_amount from invoice_transport.net_only_active
     ) x group by 1,2
   )
   select 1 from expected e full join
     (select store_id, day, documents, purchase_net from invoice_transport.report_monthly where documents is not null) r
     using(store_id,day)
   where e.documents is distinct from r.documents or e.purchase_net is distinct from r.purchase_net
 ) then raise exception 'monthly confirmed totals mismatch'; end if;
 if exists (select 1 from invoice_transport.report_daily where net_only_documents > 0 and (purchase_tax is not null or purchase_gross is not null))
 or exists (select 1 from invoice_transport.report_monthly where net_only_documents > 0 and (purchase_tax is not null or purchase_gross is not null))
 then raise exception 'incomplete purchase total exposed as complete'; end if;
 if exists (
   select 1 from pg_class c join pg_namespace n on n.oid=c.relnamespace
   cross join (values ('anon'),('authenticated'),('service_role')) roles(role_name)
   where n.nspname='invoice_transport' and c.relname in ('report_daily','report_monthly')
     and (has_schema_privilege(roles.role_name,n.oid,'USAGE') or has_table_privilege(roles.role_name,c.oid,'SELECT')
          or not coalesce(c.reloptions @> array['security_invoker=true'],false))
 ) then raise exception 'report privacy regression'; end if;
end $check$;
