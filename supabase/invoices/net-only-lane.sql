-- Private net-only posting lane. Existing invoice tables, statuses and tax reports remain unchanged.
create table invoice_transport.net_only_vendor_basis (
 store_id uuid not null references public.stores(id),
 observed_vendor text not null,
 vendor_key text not null check (length(btrim(vendor_key))>0),
 canonical_vendor text not null,
 confirmed_on date not null,
 primary key (store_id,observed_vendor)
);
create table invoice_transport.net_only_purchases (
 store_id uuid not null,
 message_id text not null,
 vendor_key text not null,
 vendor text not null,
 delivery_date date not null,
 document_number text not null check (document_number ~ '^[A-Za-z0-9-]{1,80}$'),
 net_amount bigint not null check(net_amount>0),
 line_items jsonb not null check(jsonb_typeof(line_items)='array'),
 verified_at timestamptz not null default now(),
 primary key(store_id,message_id),
 unique(store_id,vendor_key,delivery_date,document_number),
 foreign key(store_id,message_id) references public.invoice_image_inbox(store_id,message_id)
);
alter table invoice_transport.net_only_vendor_basis enable row level security;
alter table invoice_transport.net_only_purchases enable row level security;
revoke all on invoice_transport.net_only_vendor_basis,invoice_transport.net_only_purchases from public,anon,authenticated,service_role;
create function invoice_transport.post_net_only(p_store uuid,p_message text) returns boolean
language plpgsql security invoker set search_path='' as $$
declare r record; v record; printed bigint; item_total bigint; lines jsonb;
begin
 -- Caller is the authorized private operator. Review must have only tax uncertainty;
 -- caller must independently confirm recipient, original/source evidence and vendor identity.
 perform 1 from public.invoice_image_inbox where store_id=p_store and message_id=p_message and status='review' for update;
 if not found then return false; end if;
 select delivery_date,observations into r from invoice_transport.review
 where store_id=p_store and message_id=p_message and reason='tax_unconfirmed';
 if not found or r.delivery_date is null then return false; end if;
 select vendor_key,canonical_vendor into v from invoice_transport.net_only_vendor_basis
 where store_id=p_store and observed_vendor=r.observations->>'vendor';
 if not found then return false; end if;
 if coalesce(r.observations->>'number','') !~ '^[A-Za-z0-9-]{1,80}$'
 or coalesce(r.observations->>'printed','') !~ '^[0-9]{1,15}$'
 or coalesce(r.observations->>'printed_line_total','') !~ '^[0-9]{1,15}$'
 or jsonb_typeof(r.observations->'lines') is distinct from 'array' then return false; end if;
 printed := (r.observations->>'printed')::bigint;
 if printed<=0 or printed<>(r.observations->>'printed_line_total')::bigint then return false; end if;
 lines:=r.observations->'lines';
 if jsonb_array_length(lines)=0 or exists(
 select 1 from jsonb_array_elements(lines) e
 where jsonb_typeof(e) is distinct from 'object' or nullif(btrim(e->>'code'),'') is null
 or coalesce(e->>'printed_amount','') !~ '^[0-9]{1,15}$') then return false; end if;
 select sum((e->>'printed_amount')::bigint) into item_total from jsonb_array_elements(lines) e;
 if item_total is distinct from printed then return false; end if;
 if exists(select 1 from public.invoice_purchases p where p.store_id=p_store and
 (p.message_id=p_message or (p.delivery_date=r.delivery_date and p.document_number=r.observations->>'number'
 and (p.vendor=v.canonical_vendor or exists(select 1 from invoice_transport.net_only_vendor_basis b where b.store_id=p_store and b.vendor_key=v.vendor_key and b.observed_vendor=p.vendor))))) then return false; end if;
 insert into invoice_transport.net_only_purchases(store_id,message_id,vendor_key,vendor,delivery_date,document_number,net_amount,line_items)
 values(p_store,p_message,v.vendor_key,v.canonical_vendor,r.delivery_date,r.observations->>'number',printed,lines)
 on conflict do nothing;
 return found;
end $$;
revoke execute on function invoice_transport.post_net_only(uuid,text) from public,anon,authenticated,service_role;
-- If a fully verified purchase is later posted, automatically suppress its net-only duplicate.
create view invoice_transport.net_only_active with(security_invoker=true) as
select n.* from invoice_transport.net_only_purchases n
where not exists(select 1 from public.invoice_purchases p where p.store_id=n.store_id and
 (p.message_id=n.message_id or (p.delivery_date=n.delivery_date and p.document_number=n.document_number and
 (p.vendor=n.vendor or exists(select 1 from invoice_transport.net_only_vendor_basis b where b.store_id=n.store_id and b.vendor_key=n.vendor_key and b.observed_vendor=p.vendor)))));
create view invoice_transport.net_only_daily with(security_invoker=true) as
select store_id,delivery_date,vendor_key,vendor,count(*) document_count,sum(net_amount) net_amount
from invoice_transport.net_only_active group by 1,2,3,4;
create view invoice_transport.net_only_monthly with(security_invoker=true) as
select store_id,date_trunc('month',delivery_date::timestamp)::date as month,vendor_key,vendor,count(*) document_count,sum(net_amount) net_amount
from invoice_transport.net_only_active group by 1,2,3,4;
revoke all on invoice_transport.net_only_active,invoice_transport.net_only_daily,invoice_transport.net_only_monthly from public,anon,authenticated,service_role;