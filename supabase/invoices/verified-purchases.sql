-- Q TOOLBOX / LINE invoice integration. Install once, substitute YOUR_PROJECT_REF.
-- Requires existing invoice_worker grants, invoice-worker-photo-read and matching store.
-- Private owner only. Keep invoice_transport outside the Data API exposed schemas.
-- Abort if http is already installed elsewhere. Do not move another app's extension.
begin;
-- Run as database owner. Requires the existing LINE inbox, worker, sales and purchase views.
create schema if not exists invoice_transport;
revoke all on schema invoice_transport from public,anon,authenticated,service_role;
create extension if not exists http with schema invoice_transport;
revoke execute on all functions in schema invoice_transport from public,anon,authenticated,service_role;

create table invoice_transport.review (
 store_id uuid, message_id text, delivery_date date, reason text not null,
 observations jsonb not null, primary key(store_id,message_id),
 foreign key(store_id,message_id) references public.invoice_image_inbox
);
create unique index invoice_document_once on public.invoice_purchases
 (store_id,delivery_date,lower(btrim(vendor)),btrim(document_number))
 where nullif(btrim(document_number),'') is not null;

-- Separate transactions: the worker must see the committed single-use grant.
create function invoice_transport.issue(p_store uuid,p_message text) returns text
language plpgsql security invoker set search_path='' as $$
declare cap text:=encode(extensions.gen_random_bytes(32),'hex');
begin
 insert into invoice_worker.photo_read_grants(grant_sha256,store_id,message_id,image_sha256,expires_at)
 select encode(sha256(convert_to(cap,'UTF8')),'hex'),store_id,message_id,image_sha256,now()+interval '2 minutes'
 from public.invoice_image_inbox where store_id=p_store and message_id=p_message and status='received';
 if not found then raise exception 'no pending image'; end if;
 return cap;
end $$;

create function invoice_transport.photo(cap text,expected_sha text) returns text
language plpgsql security invoker set search_path=invoice_transport,pg_catalog as $$
declare r http_response; b bytea;
begin
 if cap is null or cap !~ '^[0-9a-f]{64}$' then raise exception 'invalid grant'; end if;
 -- pgsql-http defaults to no redirects.
 select * into r from http(('POST','https://YOUR_PROJECT_REF.supabase.co/functions/v1/invoice-worker-photo-read',
 array[http_header('x-invoice-photo-grant',cap)],'application/json','{}')::http_request);
 if r.status is distinct from 200 then raise exception 'photo unavailable (%)',r.status; end if;
 b:=text_to_bytea(r.content);
 if encode(sha256(b),'hex') is distinct from expected_sha then raise exception 'hash mismatch'; end if;
 return replace(encode(b,'base64'),chr(10),'');
end $$;

create function invoice_transport.post(p_store uuid,p_message text,p_sha text,p_vendor text,p_day date,
 p_number text,p_category text,p_net bigint,p_tax bigint,p_gross bigint,p_lines jsonb,p_rates jsonb)
returns boolean language plpgsql security invoker set search_path='' as $$
begin
 perform 1 from public.invoice_image_inbox where store_id=p_store and message_id=p_message
 and image_sha256=p_sha and status='received' for update;
 if not found then return false; end if;
 if nullif(trim(p_number),'') is null or p_net<=0 or p_net+p_tax<>p_gross
 or (select sum(amount) from jsonb_to_recordset(p_lines) l(amount bigint)) is distinct from p_net
 or exists(select 1 from jsonb_to_recordset(p_lines) l(amount bigint,rate int,code text)
 where amount is null or amount<0 or rate is null or rate not in(8,10) or nullif(trim(code),'') is null)
 or (select sum(tax) from jsonb_to_recordset(p_rates) r(tax bigint)) is distinct from p_tax
 or exists(with l as (select rate,sum(amount) n from jsonb_to_recordset(p_lines) x(rate int,amount bigint) group by rate),
 r as (select rate,net,tax,count(*) over(partition by rate) c from jsonb_to_recordset(p_rates) x(rate int,net bigint,tax bigint))
 select 1 from l full join r using(rate) where n is null or net is distinct from n or c<>1 or tax is null or abs(net*rate-100*tax)>=100)
 then raise exception 'invalid document totals'; end if;
 insert into public.invoice_purchases(store_id,message_id,vendor,delivery_date,document_number,category,net_amount,tax_amount,gross_amount,line_items,tax_breakdown)
 values(p_store,p_message,p_vendor,p_day,p_number,p_category,p_net,p_tax,p_gross,p_lines,p_rates)
 on conflict do nothing;
 if not found then return false; end if;
 update public.invoice_image_inbox set status='processed' where store_id=p_store and message_id=p_message;
 return true;
end $$;

create view invoice_transport.report_daily with(security_invoker=true) as
with p as (select store_id,delivery_date as day,sum(document_count) documents,
sum(net_amount) purchase_net,sum(tax_amount) purchase_tax,sum(gross_amount) purchase_gross
from public.invoice_purchase_daily group by 1,2),
s as (select store_id,business_date as day,
sum(sales_net) sales_net,count(sales_net) sales_days from public.sales_daily group by 1,2),
q as (select store_id,delivery_date as day,
count(*) filter(where reason<>'duplicate') review_images,count(*) filter(where reason='duplicate') duplicates
from invoice_transport.review join public.invoice_image_inbox using(store_id,message_id) where status='review' group by 1,2)
select store_id,day,sales_net,sales_days,documents,purchase_net,purchase_tax,purchase_gross,
round(100*purchase_net/nullif(sales_net,0),2) purchase_pct,coalesce(review_images,0) review_images,coalesce(duplicates,0) duplicates
from s full join p using(store_id,day) full join q using(store_id,day);
create view invoice_transport.report_monthly with(security_invoker=true) as
with p as (select store_id,month as day,sum(document_count) documents,
sum(net_amount) purchase_net,sum(tax_amount) purchase_tax,sum(gross_amount) purchase_gross
from public.invoice_purchase_monthly group by 1,2),
s as (select store_id,date_trunc('month',business_date::timestamp)::date as day,
sum(sales_net) sales_net,count(sales_net) sales_days from public.sales_daily group by 1,2),
q as (select store_id,date_trunc('month',delivery_date::timestamp)::date as day,
count(*) filter(where reason<>'duplicate') review_images,count(*) filter(where reason='duplicate') duplicates
from invoice_transport.review join public.invoice_image_inbox using(store_id,message_id) where status='review' group by 1,2)
select store_id,day,sales_net,sales_days,documents,purchase_net,purchase_tax,purchase_gross,
round(100*purchase_net/nullif(sales_net,0),2) purchase_pct,coalesce(review_images,0) review_images,coalesce(duplicates,0) duplicates
from s full join p using(store_id,day) full join q using(store_id,day);
revoke all on all tables in schema invoice_transport from public,anon,authenticated,service_role;
revoke execute on all functions in schema invoice_transport from public,anon,authenticated,service_role;
create view invoice_transport.vendor_daily with(security_invoker=true) as
select store_id,delivery_date,vendor,count(*) documents,sum(net_amount) net_amount,
 sum(tax_amount) tax_amount,sum(gross_amount) gross_amount
from public.invoice_purchases group by 1,2,3;
revoke all on invoice_transport.vendor_daily from public,anon,authenticated,service_role;

create function invoice_transport.compare_sheet(p_store uuid,p_day date,p_vendor text,p_basis text,p_excel bigint)
returns table(documents bigint,amount numeric,delta numeric,result text)
language sql stable security invoker set search_path='' as $$
 with v as (select documents,case p_basis when '税込' then gross_amount when '税抜' then net_amount end amount
 from invoice_transport.vendor_daily where store_id=p_store and delivery_date=p_day and vendor=p_vendor)
 select v.documents,v.amount,v.amount-p_excel,case
 when v.amount is null then 'NO_VERIFIED_AMOUNT'
 when p_excel is null then 'BLANK'
 when v.amount=p_excel then 'MATCH' else 'DIFFERENCE' end
 from (values(1)) dummy(i) left join v on true
$$;
revoke execute on function invoice_transport.compare_sheet(uuid,date,text,text,bigint) from public,anon,authenticated,service_role;
commit;
