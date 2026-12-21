-- Apply after verified-purchases.sql and net-only-multi-documents.sql. Owner-only.
-- Gross-only receipt: explicit original gross basis; never derive net or tax.

create table if not exists invoice_transport.gross_only_purchases (
  store_id uuid not null,
  message_id text not null,
  vendor text not null check (vendor='アスクル'),
  delivery_date date not null,
  document_number text not null check (document_number ~ '^[A-Za-z0-9-]{1,80}$'),
  gross_amount bigint not null check (gross_amount>0),
  line_items jsonb not null check (jsonb_typeof(line_items)='array'),
  verified_at timestamptz not null default now(),
  primary key(store_id,message_id),
  unique(store_id,vendor,delivery_date,document_number),
  foreign key(store_id,message_id) references public.invoice_image_inbox(store_id,message_id)
);
alter table invoice_transport.gross_only_purchases enable row level security;
revoke all on invoice_transport.gross_only_purchases from public,anon,authenticated,service_role;
create or replace function invoice_transport.post_gross_only(p_store uuid,p_message text) returns boolean
language plpgsql security invoker set search_path='' as $fn$
declare r record; printed bigint; item_total numeric; lines jsonb;
begin
  perform 1 from public.invoice_image_inbox where store_id=p_store and message_id=p_message and status='review' for update;
  if not found then return false; end if;
  select delivery_date,observations into r from invoice_transport.review
  where store_id=p_store and message_id=p_message and reason='gross_only_no_net';
  if not found or r.delivery_date is null then return false; end if;
  if r.observations->>'vendor' is distinct from 'アスクル'
  or r.observations->>'source_basis' is distinct from '税込（原本に全額消費税込み明記）'
  or coalesce(r.observations->>'number','') !~ '^[A-Za-z0-9-]{1,80}$'
  or coalesce(r.observations->>'printed','') !~ '^[0-9]{1,15}$'
  or coalesce(r.observations->>'printed_line_total','') !~ '^[0-9]{1,15}$'
  or jsonb_typeof(r.observations->'lines') is distinct from 'array' then return false; end if;
  printed:=(r.observations->>'printed')::bigint;
  lines:=r.observations->'lines';
  if printed<=0 or printed<>(r.observations->>'printed_line_total')::bigint
  or jsonb_array_length(lines)=0 or jsonb_array_length(lines)>1000 or exists(
    select 1 from jsonb_array_elements(lines) e
    where jsonb_typeof(e) is distinct from 'object' or nullif(btrim(e->>'code'),'') is null
    or nullif(btrim(e->>'name'),'') is null
    or coalesce(e->>'printed_amount','') !~ '^[0-9]{1,15}$'
    or (e ? 'rate' and coalesce(e->>'rate','') not in ('8','10'))
    or (e ? 'quantity' and coalesce(e->>'quantity','') !~ '^[0-9]{1,12}(\.[0-9]{1,6})?$')
    or (e ? 'printed_unit_price' and coalesce(e->>'printed_unit_price','') !~ '^[0-9]{1,15}$')
  ) then return false; end if;
  if exists(select 1 from jsonb_array_elements(lines) e
    where e ? 'quantity' and e ? 'printed_unit_price' and
    (e->>'quantity')::numeric*(e->>'printed_unit_price')::numeric<>(e->>'printed_amount')::numeric) then return false; end if;
  select sum((e->>'printed_amount')::numeric) into item_total from jsonb_array_elements(lines) e;
  if item_total is distinct from printed::numeric then return false; end if;
  if exists(select 1 from public.invoice_purchases p where p.store_id=p_store and
    (p.message_id=p_message or (p.vendor in ('アスクル','ASKUL') and p.delivery_date=r.delivery_date and p.document_number=r.observations->>'number')))
    or exists(select 1 from invoice_transport.net_only_active n where n.store_id=p_store and
    (n.message_id=p_message or (n.vendor in ('アスクル','ASKUL') and n.delivery_date=r.delivery_date and n.document_number=r.observations->>'number'))) then return false; end if;
  insert into invoice_transport.gross_only_purchases(store_id,message_id,vendor,delivery_date,document_number,gross_amount,line_items)
  values(p_store,p_message,'アスクル',r.delivery_date,r.observations->>'number',printed,lines) on conflict do nothing;
  return found;
end $fn$;
revoke all on function invoice_transport.post_gross_only(uuid,text) from public,anon,authenticated,service_role;
create or replace view invoice_transport.gross_only_active with (security_invoker=true) as
select g.* from invoice_transport.gross_only_purchases g
where not exists(select 1 from public.invoice_purchases p where p.store_id=g.store_id and
 (p.message_id=g.message_id or (p.vendor in ('アスクル','ASKUL') and p.delivery_date=g.delivery_date and p.document_number=g.document_number)))
and not exists(select 1 from invoice_transport.net_only_active n where n.store_id=g.store_id and
 (n.message_id=g.message_id or (n.vendor in ('アスクル','ASKUL') and n.delivery_date=g.delivery_date and n.document_number=g.document_number)));
revoke all on invoice_transport.gross_only_active from public,anon,authenticated,service_role;
create or replace view invoice_transport.purchase_facts with (security_invoker=true) as
select p.store_id,p.message_id,coalesce(b.canonical_vendor,case when p.vendor='ASKUL' then 'アスクル' else p.vendor end) vendor,p.delivery_date,p.document_number,
 p.net_amount::numeric net_amount,p.tax_amount::numeric tax_amount,p.gross_amount::numeric gross_amount,'full'::text basis
from public.invoice_purchases p
left join lateral (select canonical_vendor from invoice_transport.net_only_vendor_basis b where b.store_id=p.store_id and b.observed_vendor=p.vendor limit 1) b on true
union all select store_id,message_id,vendor,delivery_date,document_number,net_amount::numeric,null::numeric,null::numeric,'net_only' from invoice_transport.net_only_active
union all select store_id,message_id,vendor,delivery_date,document_number,null::numeric,null::numeric,gross_amount::numeric,'gross_only' from invoice_transport.gross_only_active;
revoke all on invoice_transport.purchase_facts from public,anon,authenticated,service_role;
create or replace view invoice_transport.vendor_daily_verified with (security_invoker=true) as
select store_id,delivery_date,vendor,count(*) documents,
 case when count(net_amount)=count(*) then sum(net_amount) end net_amount,
 case when count(tax_amount)=count(*) then sum(tax_amount) end tax_amount,
 case when count(gross_amount)=count(*) then sum(gross_amount) end gross_amount,
 sum(net_amount) net_known,sum(gross_amount) gross_known
from invoice_transport.purchase_facts group by store_id,delivery_date,vendor;
revoke all on invoice_transport.vendor_daily_verified from public,anon,authenticated,service_role;
create or replace function invoice_transport.compare_sheet(p_store uuid,p_day date,p_vendor text,p_basis text,p_excel bigint)
returns table(documents bigint,amount numeric,delta numeric,result text)
language sql stable security invoker set search_path='' as $fn$
with v as (
 select documents,case p_basis when '税込' then gross_amount when '税抜' then net_amount end amount
 from invoice_transport.vendor_daily_verified where store_id=p_store and delivery_date=p_day
 and vendor=coalesce((select canonical_vendor from invoice_transport.net_only_vendor_basis where store_id=p_store and observed_vendor=p_vendor limit 1),case when p_vendor='ASKUL' then 'アスクル' else p_vendor end)
)
select v.documents,v.amount,v.amount-p_excel,case when v.amount is null then 'NO_VERIFIED_AMOUNT'
when p_excel is null then 'BLANK' when v.amount=p_excel then 'MATCH' else 'DIFFERENCE' end
from (values(1)) dummy(i) left join v on true
$fn$;
revoke all on function invoice_transport.compare_sheet(uuid,date,text,text,bigint) from public,anon,authenticated,service_role;

