-- Private multi-document tax-exclusive lane. One image may contain 2..10
-- individually verified documents from the same approved vendor and delivery day.
-- No images, store identifiers, customer data, or credentials in this migration.
create table invoice_transport.net_only_multi_purchases (
 store_id uuid not null, message_id text not null, vendor_key text not null,
 vendor text not null, delivery_date date not null, document_number text not null
 check (document_number ~ '^[A-Za-z0-9-]{1,80}$'),
 net_amount bigint not null check(net_amount>0),
 line_items jsonb not null check(jsonb_typeof(line_items)='array'),
 verified_at timestamptz not null default now(),
 primary key(store_id,message_id,document_number),
 unique(store_id,vendor_key,delivery_date,document_number),
 foreign key(store_id,message_id) references public.invoice_image_inbox(store_id,message_id)
);
alter table invoice_transport.net_only_multi_purchases enable row level security;
revoke all on invoice_transport.net_only_multi_purchases from public,anon,authenticated,service_role;

create function invoice_transport.post_net_only_multi(p_store uuid,p_message text)
returns boolean language plpgsql security invoker set search_path='' as $$
declare r record; v record; docs jsonb; d jsonb; lines jsonb; amount bigint;
 total bigint:=0; qty int; n int; inserted int; doc_no text;
begin
 perform 1 from public.invoice_image_inbox where store_id=p_store and message_id=p_message and status='review' for update;
 if not found then return false; end if;
 select delivery_date,observations into r from invoice_transport.review
 where store_id=p_store and message_id=p_message and reason='multiple_no_tax';
 if not found or r.delivery_date is null then return false; end if;
 select vendor_key,canonical_vendor into v from invoice_transport.net_only_vendor_basis
 where store_id=p_store and observed_vendor=r.observations->>'vendor';
 if not found then return false; end if;
 if r.observations->>'source_verified' is distinct from 'true'
 or coalesce(r.observations->>'printed','') !~ '^[0-9]{1,12}$'
 or jsonb_typeof(r.observations->'documents') is distinct from 'array' then return false; end if;
 docs:=r.observations->'documents'; qty:=jsonb_array_length(docs);
 if qty < 2 or qty > 10 then return false; end if;
 if exists(select 1 from invoice_transport.net_only_multi_purchases where store_id=p_store and message_id=p_message)
 or exists(select 1 from invoice_transport.net_only_purchases where store_id=p_store and message_id=p_message)
 or exists(select 1 from public.invoice_purchases where store_id=p_store and message_id=p_message) then return false; end if;
 select count(distinct e->>'number') into n from jsonb_array_elements(docs) e;
 if n<>qty then return false; end if;
 for d in select * from jsonb_array_elements(docs) loop
  doc_no:=d->>'number';
  if jsonb_typeof(d) is distinct from 'object'
  or coalesce(doc_no,'') !~ '^[A-Za-z0-9-]{1,80}$'
  or coalesce(d->>'printed','') !~ '^[0-9]{1,12}$'
  or d->>'delivery_date' is distinct from r.delivery_date::text
  or d->>'vendor' is distinct from r.observations->>'vendor'
  or jsonb_typeof(d->'lines') is distinct from 'array' then return false; end if;
  lines:=d->'lines'; amount:=(d->>'printed')::bigint;
  if amount<=0 or jsonb_array_length(lines)=0 or jsonb_array_length(lines)>500
   or exists(select 1 from jsonb_array_elements(lines) e where jsonb_typeof(e) is distinct from 'object'
   or nullif(btrim(e->>'code'),'') is null or coalesce(e->>'printed_amount','') !~ '^[0-9]{1,12}$') then return false; end if;
  if (select sum((e->>'printed_amount')::bigint) from jsonb_array_elements(lines) e) is distinct from amount then return false; end if;
  if exists(select 1 from invoice_transport.net_only_purchases s where s.store_id=p_store and s.vendor_key=v.vendor_key and s.delivery_date=r.delivery_date and s.document_number=doc_no)
  or exists(select 1 from invoice_transport.net_only_multi_purchases s where s.store_id=p_store and s.vendor_key=v.vendor_key and s.delivery_date=r.delivery_date and s.document_number=doc_no)
  or exists(select 1 from public.invoice_purchases p where p.store_id=p_store and p.delivery_date=r.delivery_date and p.document_number=doc_no and (p.vendor=v.canonical_vendor or exists(select 1 from invoice_transport.net_only_vendor_basis b where b.store_id=p_store and b.vendor_key=v.vendor_key and b.observed_vendor=p.vendor))) then return false; end if;
  total:=total+amount;
 end loop;
 if total<>(r.observations->>'printed')::bigint then return false; end if;
 insert into invoice_transport.net_only_multi_purchases(store_id,message_id,vendor_key,vendor,delivery_date,document_number,net_amount,line_items)
 select p_store,p_message,v.vendor_key,v.canonical_vendor,r.delivery_date,e->>'number',(e->>'printed')::bigint,e->'lines'
 from jsonb_array_elements(docs) e;
 get diagnostics inserted=row_count;
 if inserted<>qty then raise exception 'multi document registration incomplete'; end if;
 return true;
end $$;
revoke all on function invoice_transport.post_net_only_multi(uuid,text) from public,anon,authenticated,service_role;

-- Legacy single-doc table/function unchanged. Preserve view column contract.
-- Normal confirmed records take priority, then single net-only, then multi.
create or replace view invoice_transport.net_only_active with (security_invoker=true) as
with combined as (
 select n.*,1 as lane from invoice_transport.net_only_purchases n
 union all
 select m.*,2 as lane from invoice_transport.net_only_multi_purchases m
), canonical as (
 select c.* from combined c
 where not exists(select 1 from public.invoice_purchases p where p.store_id=c.store_id
 and (p.message_id=c.message_id or (p.delivery_date=c.delivery_date and p.document_number=c.document_number
 and (p.vendor=c.vendor or exists(select 1 from invoice_transport.net_only_vendor_basis b
 where b.store_id=c.store_id and b.vendor_key=c.vendor_key and b.observed_vendor=p.vendor)))))
), ranked as (
 select c.*,row_number() over(partition by store_id,vendor_key,delivery_date,document_number order by lane,verified_at,message_id) as rn from canonical c
)
select store_id,message_id,vendor_key,vendor,delivery_date,document_number,net_amount,line_items,verified_at from ranked where rn=1;
revoke all on invoice_transport.net_only_active from public,anon,authenticated,service_role;
-- Image counts must use this distinct view, not document count.
create view invoice_transport.net_only_resolved_images with (security_invoker=true) as
 select distinct store_id,message_id from invoice_transport.net_only_active;
revoke all on invoice_transport.net_only_resolved_images from public,anon,authenticated,service_role;
