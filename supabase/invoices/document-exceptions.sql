-- Q AUTO INVOICE exception lane v1. Owner-only; no Data API exposure.
-- Existing normal purchase facts and reports remain unchanged.
create table invoice_transport.document_exceptions (
 store_id uuid not null, message_id text not null, kind text not null
   check(kind in ('return','shortage','correction','partial_delivery')),
 vendor text, event_day date, document_number text,
 lines jsonb not null default '[]'::jsonb check(jsonb_typeof(lines)='array' and jsonb_array_length(lines)<=100),
 state text not null default 'review'
   check(state in ('review','notice_ready','credit_verified')),
 original_message_id text, original_document_number text, original_delivery_date date,
 basis text check(basis in ('full','net_only','gross_only')),
 credit_net bigint check(credit_net>0), credit_tax bigint check(credit_tax>=0), credit_gross bigint check(credit_gross>0),
 created_at timestamptz not null default now(), verified_at timestamptz,
 primary key(store_id,message_id),
 foreign key(store_id,message_id) references public.invoice_image_inbox(store_id,message_id),
 foreign key(store_id,original_message_id) references public.invoice_image_inbox(store_id,message_id),
 check (state<>'notice_ready' or kind='shortage'),
 check (state<>'credit_verified' or (
   kind='return' and original_message_id is not null and original_document_number is not null
   and original_delivery_date is not null and document_number is not null and event_day is not null
   and basis is not null and verified_at is not null and
   case basis
   when 'full' then credit_net is not null and credit_tax is not null and credit_gross is not null and credit_net::numeric+credit_tax=credit_gross
   when 'net_only' then credit_net is not null and credit_tax is null and credit_gross is null
   when 'gross_only' then credit_gross is not null and credit_net is null and credit_tax is null
   else false end)),
 check(state='credit_verified' or (credit_net is null and credit_tax is null and credit_gross is null and basis is null))
);
create unique index document_exception_number_once on invoice_transport.document_exceptions
 (store_id, lower(btrim(vendor)),event_day,btrim(document_number))
 where nullif(btrim(document_number),'') is not null and vendor is not null and event_day is not null;
create index document_exceptions_original_idx on invoice_transport.document_exceptions
 (store_id,original_message_id,original_document_number,original_delivery_date) where state='credit_verified';
alter table invoice_transport.document_exceptions enable row level security;
revoke all on invoice_transport.document_exceptions from public,anon,authenticated,service_role;

-- Confirmed classification only; incoming image must have been checked against the original.
-- No automatic external message, no financial posting, no sender identity collection.
create function invoice_transport.stage_document_exception(
 p_store uuid,p_message text,p_sha text,p_kind text,p_vendor text,p_day date,p_number text,p_lines jsonb,p_source_verified boolean
) returns text
language plpgsql security invoker set search_path='' as $$
declare v_state text:='review'; v_vendor text:=nullif(btrim(p_vendor),''); v_num text:=nullif(btrim(p_number),'');
begin
 if p_source_verified is distinct from true or p_kind is null or p_kind not in ('return','shortage','correction','partial_delivery')
    or p_lines is null or jsonb_typeof(p_lines) is distinct from 'array'
    or jsonb_array_length(p_lines)>100 or octet_length(p_lines::text)>100000
    or length(v_vendor)>200 or length(v_num)>200 then raise exception 'exception classification requires verified evidence'; end if;
 perform 1 from public.invoice_image_inbox where store_id=p_store and message_id=p_message
    and image_sha256=p_sha and status='received' for update;
 if not found then return 'NOT_PENDING'; end if;
 if exists(select 1 from invoice_transport.purchase_facts where store_id=p_store and message_id=p_message)
    or exists(select 1 from invoice_transport.review where store_id=p_store and message_id=p_message) then return 'CONFLICT_REVIEW'; end if;
 -- A clear shortage notice may be queued for an internal manager to see, not sent externally.
 if p_kind='shortage' and v_vendor is not null and p_day is not null and jsonb_array_length(p_lines)>0
    and not exists(select 1 from jsonb_array_elements(p_lines) e where
       jsonb_typeof(e) is distinct from 'object'
       or case when jsonb_typeof(e->'name')='string' then nullif(btrim(e->>'name'),'') is null or length(e->>'name')>200 else true end
       or case when jsonb_typeof(e->'unit')='string' then nullif(btrim(e->>'unit'),'') is null or length(e->>'unit')>30 else true end
       or case when jsonb_typeof(e->'missing_quantity')='number' then (e->>'missing_quantity')::numeric<=0 else true end
       or case when e ? 'ordered_quantity' or e ? 'delivered_quantity' then
         case when jsonb_typeof(e->'ordered_quantity')='number' and jsonb_typeof(e->'delivered_quantity')='number'
           and jsonb_typeof(e->'missing_quantity')='number' then
            (e->>'ordered_quantity')::numeric<0 or (e->>'delivered_quantity')::numeric<0 or
            (e->>'ordered_quantity')::numeric-(e->>'delivered_quantity')::numeric<>(e->>'missing_quantity')::numeric
           else true end else false end)
 then v_state:='notice_ready'; end if;
 insert into invoice_transport.document_exceptions(store_id,message_id,kind,vendor,event_day,document_number,lines,state)
 values(p_store,p_message,p_kind,v_vendor,p_day,v_num,p_lines,v_state) on conflict do nothing;
 if not found then return 'DUPLICATE_CANDIDATE'; end if;
 insert into invoice_transport.review(store_id,message_id,delivery_date,reason,observations)
 values(p_store,p_message,p_day,'exception_'||p_kind,jsonb_build_object('kind',p_kind,'state',v_state,'verified_classification',true));
 update public.invoice_image_inbox set status='review' where store_id=p_store and message_id=p_message;
 return upper(v_state);
end $$;
revoke execute on function invoice_transport.stage_document_exception(uuid,text,text,text,text,date,text,jsonb,boolean) from public,anon,authenticated,service_role;

-- Narrow first release: whole-document return only. All amounts are positive magnitudes
-- transcribed from the return original; same exact original, same basis and complete
-- item-code/amount match. Partial/mixed/insufficient evidence stays review.
-- An original row lock serializes competing returns. Independent cash/credit notes and
-- correction documents are not credited here. Never infer tax or reverse an original twice.
create function invoice_transport.verify_whole_return(
 p_store uuid,p_message text,p_original_message text,p_original_number text,p_original_day date,
 p_net bigint,p_tax bigint,p_gross bigint,p_source_verified boolean,p_link_verified boolean
) returns text
language plpgsql security invoker set search_path='' as $$
declare e invoice_transport.document_exceptions%rowtype; f record; n bigint; orig_lines jsonb; amt_key text;
begin
 if p_source_verified is distinct from true or p_link_verified is distinct from true then return 'EVIDENCE_REQUIRED'; end if;
 if p_message=p_original_message or nullif(btrim(p_original_number),'') is null or p_original_day is null then return 'ORIGINAL_REQUIRED'; end if;
 -- Serialize against other credit approvals against the same original image.
 perform 1 from public.invoice_image_inbox where store_id=p_store and message_id=p_original_message for update;
 if not found then return 'ORIGINAL_REQUIRED'; end if;
 select * into e from invoice_transport.document_exceptions where store_id=p_store and message_id=p_message for update;
 if not found or e.kind<>'return' then return 'NOT_RETURN'; end if;
 if e.state='credit_verified' then return 'ALREADY_VERIFIED'; end if;
 if e.state<>'review' or e.vendor is null or e.event_day is null or e.document_number is null
    or e.event_day<p_original_day then return 'EVIDENCE_REQUIRED'; end if;
 select count(*) into n from invoice_transport.purchase_facts
 where store_id=p_store and message_id=p_original_message and document_number=btrim(p_original_number) and delivery_date=p_original_day
 and lower(btrim(vendor))=lower(btrim(e.vendor));
 if n<>1 then return 'ORIGINAL_NOT_UNIQUE'; end if;
 select * into f from invoice_transport.purchase_facts
 where store_id=p_store and message_id=p_original_message and document_number=btrim(p_original_number) and delivery_date=p_original_day
 and lower(btrim(vendor))=lower(btrim(e.vendor));
 if f.basis is null or f.basis not in ('full','net_only','gross_only') then return 'BASIS_UNKNOWN'; end if;
 if p_net::numeric is distinct from f.net_amount or p_tax::numeric is distinct from f.tax_amount or p_gross::numeric is distinct from f.gross_amount
    or p_net<=0 or p_tax<0 or p_gross<=0 then return 'PARTIAL_OR_AMOUNT_MISMATCH'; end if;
 if exists(select 1 from invoice_transport.document_exceptions x where x.store_id=p_store and x.original_message_id=p_original_message
    and x.original_document_number=btrim(p_original_number) and x.original_delivery_date=p_original_day and x.state='credit_verified')
 then return 'ORIGINAL_ALREADY_CREDITED'; end if;
 if exists(select 1 from invoice_transport.purchase_facts x where x.store_id=p_store and x.delivery_date=e.event_day
    and lower(btrim(x.vendor))=lower(btrim(e.vendor)) and btrim(x.document_number)=e.document_number)
 then return 'DOCUMENT_NUMBER_COLLISION'; end if;
 if f.basis='full' then
   select line_items into orig_lines from public.invoice_purchases where store_id=p_store and message_id=p_original_message;
   amt_key:='amount';
 elsif f.basis='net_only' then
   select line_items into orig_lines from invoice_transport.net_only_active where store_id=p_store and message_id=p_original_message and document_number=btrim(p_original_number) and delivery_date=p_original_day;
   amt_key:='printed_amount';
 else
   select line_items into orig_lines from invoice_transport.gross_only_active where store_id=p_store and message_id=p_original_message and document_number=btrim(p_original_number) and delivery_date=p_original_day;
   amt_key:='printed_amount';
 end if;
 if orig_lines is null or jsonb_typeof(orig_lines)<>'array' or jsonb_array_length(orig_lines)=0 or jsonb_array_length(e.lines)=0
    or exists(select 1 from jsonb_array_elements(e.lines) t where
       jsonb_typeof(t->'code') is distinct from 'string' or nullif(btrim(t->>'code'),'') is null
       or case when jsonb_typeof(t->'amount')='number' then (t->>'amount')::numeric<0 else true end)
    or exists(select 1 from jsonb_array_elements(orig_lines) t where
       jsonb_typeof(t->'code') is distinct from 'string' or nullif(btrim(t->>'code'),'') is null
       or case when jsonb_typeof(t->amt_key)='number' then (t->>amt_key)::numeric<0 else true end)
 then return 'LINE_EVIDENCE_REQUIRED'; end if;
 if exists(
   with a as (select btrim(t->>'code') code,sum((t->>'amount')::numeric) amount from jsonb_array_elements(e.lines) t group by 1),
        b as (select btrim(t->>'code') code,sum((t->>amt_key)::numeric) amount from jsonb_array_elements(orig_lines) t group by 1)
   select 1 from a full join b using(code) where a.amount is distinct from b.amount)
 or (select sum((t->>'amount')::numeric) from jsonb_array_elements(e.lines) t) is distinct from coalesce(p_net,p_gross)::numeric
 then return 'LINE_MISMATCH'; end if;
 update invoice_transport.document_exceptions set state='credit_verified',original_message_id=p_original_message,
  original_document_number=btrim(p_original_number),original_delivery_date=p_original_day,basis=f.basis,
  credit_net=p_net,credit_tax=p_tax,credit_gross=p_gross,verified_at=now()
 where store_id=p_store and message_id=p_message;
 return 'CREDIT_VERIFIED';
end $$;
revoke execute on function invoice_transport.verify_whole_return(uuid,text,text,text,date,bigint,bigint,bigint,boolean,boolean) from public,anon,authenticated,service_role;

-- Partial-return v1 accepts only explicitly identified items with matching quantity/unit
-- and original amount; full-tax originals must have one verified tax rate. Mixed-rate
-- partial credits, unknown units, missing original data, and rounding uncertainty stay review.
create function invoice_transport.verify_partial_return(
 p_store uuid,p_message text,p_original_message text,p_original_number text,p_original_day date,
 p_net bigint,p_tax bigint,p_gross bigint,p_source_verified boolean,p_link_verified boolean
) returns text
language plpgsql security invoker set search_path='' as $$
declare e invoice_transport.document_exceptions%rowtype; f record; n bigint; orig_lines jsonb; amt_key text;
 a_total numeric; o_total numeric; o_rate int; used_net numeric; used_tax numeric; used_gross numeric;
begin
 if p_source_verified is distinct from true or p_link_verified is distinct from true then return 'EVIDENCE_REQUIRED'; end if;
 if p_message=p_original_message or nullif(btrim(p_original_number),'') is null or p_original_day is null then return 'ORIGINAL_REQUIRED'; end if;
 perform 1 from public.invoice_image_inbox where store_id=p_store and message_id=p_original_message for update;
 if not found then return 'ORIGINAL_REQUIRED'; end if;
 select * into e from invoice_transport.document_exceptions where store_id=p_store and message_id=p_message for update;
 if not found or e.kind<>'return' then return 'NOT_RETURN'; end if;
 if e.state='credit_verified' then return 'ALREADY_VERIFIED'; end if;
 if e.state<>'review' or e.vendor is null or e.event_day is null or e.document_number is null or e.event_day<p_original_day then return 'EVIDENCE_REQUIRED'; end if;
 select count(*) into n from invoice_transport.purchase_facts where store_id=p_store and message_id=p_original_message
  and document_number=btrim(p_original_number) and delivery_date=p_original_day and lower(btrim(vendor))=lower(btrim(e.vendor));
 if n<>1 then return 'ORIGINAL_NOT_UNIQUE'; end if;
 select * into f from invoice_transport.purchase_facts where store_id=p_store and message_id=p_original_message
  and document_number=btrim(p_original_number) and delivery_date=p_original_day and lower(btrim(vendor))=lower(btrim(e.vendor));
 if f.basis is null or f.basis not in ('full','net_only','gross_only') then return 'BASIS_UNKNOWN'; end if;
 if exists(select 1 from invoice_transport.purchase_facts x where x.store_id=p_store and x.delivery_date=e.event_day
  and lower(btrim(x.vendor))=lower(btrim(e.vendor)) and btrim(x.document_number)=e.document_number) then return 'DOCUMENT_NUMBER_COLLISION'; end if;
 if f.basis='full' then
  if p_net is null or p_tax is null or p_gross is null or p_net<=0 or p_tax<0 or p_gross<=0 or p_net::numeric+p_tax<>p_gross then return 'BASIS_OR_TOTAL_MISMATCH'; end if;
  select line_items into orig_lines from public.invoice_purchases where store_id=p_store and message_id=p_original_message;
  amt_key:='amount'; a_total:=p_net; o_total:=f.net_amount;
 elsif f.basis='net_only' then
  if p_net is null or p_net<=0 or p_tax is not null or p_gross is not null then return 'BASIS_OR_TOTAL_MISMATCH'; end if;
  select line_items into orig_lines from invoice_transport.net_only_active where store_id=p_store and message_id=p_original_message
   and document_number=btrim(p_original_number) and delivery_date=p_original_day;
  amt_key:='printed_amount'; a_total:=p_net; o_total:=f.net_amount;
 else
  if p_gross is null or p_gross<=0 or p_tax is not null or p_net is not null then return 'BASIS_OR_TOTAL_MISMATCH'; end if;
  select line_items into orig_lines from invoice_transport.gross_only_active where store_id=p_store and message_id=p_original_message
   and document_number=btrim(p_original_number) and delivery_date=p_original_day;
  amt_key:='printed_amount'; a_total:=p_gross; o_total:=f.gross_amount;
 end if;
 if a_total is null or o_total is null or a_total>=o_total then return 'USE_WHOLE_OR_REVIEW'; end if;
 if orig_lines is null or jsonb_typeof(orig_lines)<>'array' or jsonb_array_length(orig_lines)=0 or jsonb_array_length(e.lines)=0 then return 'LINE_EVIDENCE_REQUIRED'; end if;
 if exists(select 1 from jsonb_array_elements(e.lines) t where
   jsonb_typeof(t->'code') is distinct from 'string' or nullif(btrim(t->>'code'),'') is null
   or jsonb_typeof(t->'unit') is distinct from 'string' or nullif(btrim(t->>'unit'),'') is null
   or case when jsonb_typeof(t->'quantity')='number' then (t->>'quantity')::numeric<=0 else true end
   or case when jsonb_typeof(t->'amount')='number' then (t->>'amount')::numeric<=0 else true end)
 then return 'LINE_EVIDENCE_REQUIRED'; end if;
 if (select sum((t->>'amount')::numeric) from jsonb_array_elements(e.lines) t) is distinct from a_total then return 'LINE_MISMATCH'; end if;
 -- Each returned item code must occur once on both sides. Don't assume unit conversion.
 if exists(select 1 from jsonb_array_elements(e.lines) t group by btrim(t->>'code') having count(*)<>1)
  or exists(select 1 from jsonb_array_elements(e.lines) t where
    (select count(*) from jsonb_array_elements(orig_lines) o where btrim(o->>'code')=btrim(t->>'code'))<>1)
 then return 'AMBIGUOUS_ITEM'; end if;
 if exists(select 1 from jsonb_array_elements(e.lines) t join lateral
   (select o from jsonb_array_elements(orig_lines) o where btrim(o->>'code')=btrim(t->>'code')) z on true
   where jsonb_typeof(o->'unit') is distinct from 'string' or btrim(o->>'unit') is distinct from btrim(t->>'unit')
    or case when jsonb_typeof(o->'quantity')='number' and jsonb_typeof(o->amt_key)='number' then
      (o->>'quantity')::numeric<=0 or (o->>amt_key)::numeric<=0 or
      (t->>'quantity')::numeric>(o->>'quantity')::numeric or
      (t->>'amount')::numeric*(o->>'quantity')::numeric<>(o->>amt_key)::numeric*(t->>'quantity')::numeric
      else true end)
 then return 'UNIT_QUANTITY_OR_PRICE_MISMATCH'; end if;
 if f.basis='full' then
  if exists(select 1 from jsonb_array_elements(orig_lines) t where jsonb_typeof(t->'rate') is distinct from 'number' or t->>'rate' not in ('8','10'))
   or (select count(distinct t->>'rate') from jsonb_array_elements(orig_lines) t)<>1 then return 'MIXED_OR_UNKNOWN_TAX'; end if;
  select min((t->>'rate')::int) into o_rate from jsonb_array_elements(orig_lines) t;
  if exists(select 1 from jsonb_array_elements(e.lines) t where t->>'rate' is distinct from o_rate::text)
   or abs(p_net::numeric*o_rate-p_tax::numeric*100)>=100 then return 'TAX_MISMATCH'; end if;
 end if;
 select coalesce(sum(credit_net),0),coalesce(sum(credit_tax),0),coalesce(sum(credit_gross),0)
 into used_net,used_tax,used_gross from invoice_transport.document_exceptions x
 where x.store_id=p_store and x.original_message_id=p_original_message and x.original_document_number=btrim(p_original_number)
  and x.original_delivery_date=p_original_day and x.state='credit_verified';
 if (p_net is not null and used_net+p_net>f.net_amount) or (p_tax is not null and used_tax+p_tax>f.tax_amount)
  or (p_gross is not null and used_gross+p_gross>f.gross_amount) then return 'OVER_CREDIT'; end if;
 -- Whole return records may lack quantity; those have already consumed the monetary balance.
 -- Otherwise, prevent cumulative quantity or amount beyond each exact original item.
 if exists(select 1 from jsonb_array_elements(e.lines) t join lateral
   (select o from jsonb_array_elements(orig_lines) o where btrim(o->>'code')=btrim(t->>'code')) z on true
   left join lateral (
      select coalesce(sum((v->>'quantity')::numeric),0) used_q,coalesce(sum((v->>'amount')::numeric),0) used_amt
      from invoice_transport.document_exceptions x cross join lateral jsonb_array_elements(x.lines) v
      where x.store_id=p_store and x.original_message_id=p_original_message and x.original_document_number=btrim(p_original_number)
       and x.original_delivery_date=p_original_day and x.state='credit_verified' and btrim(v->>'code')=btrim(t->>'code')
   ) c on true where c.used_q+(t->>'quantity')::numeric>(o->>'quantity')::numeric
      or c.used_amt+(t->>'amount')::numeric>(o->>amt_key)::numeric)
 then return 'OVER_ITEM_CREDIT'; end if;
 update invoice_transport.document_exceptions set state='credit_verified',original_message_id=p_original_message,
  original_document_number=btrim(p_original_number),original_delivery_date=p_original_day,basis=f.basis,
  credit_net=p_net,credit_tax=p_tax,credit_gross=p_gross,verified_at=now()
 where store_id=p_store and message_id=p_message;
 return 'CREDIT_VERIFIED';
end $$;
revoke execute on function invoice_transport.verify_partial_return(uuid,text,text,text,date,bigint,bigint,bigint,boolean,boolean) from public,anon,authenticated,service_role;

-- Explicitly separate exception queue and return-aware preview. Financial values never
-- change for shortage/correction/partial delivery. Signed credit is visible only after verification.
create view invoice_transport.exception_manager_queue with(security_invoker=true) as
 select store_id,message_id,kind,vendor,event_day,document_number,lines,state,created_at
 from invoice_transport.document_exceptions where state in ('review','notice_ready');
revoke all on invoice_transport.exception_manager_queue from public,anon,authenticated,service_role;

create view invoice_transport.adjustment_facts with(security_invoker=true) as
 select store_id,message_id,vendor,event_day as delivery_date,document_number,
   -credit_net::numeric as net_delta,-credit_tax::numeric as tax_delta,-credit_gross::numeric as gross_delta,basis
 from invoice_transport.document_exceptions where state='credit_verified';
revoke all on invoice_transport.adjustment_facts from public,anon,authenticated,service_role;

create view invoice_transport.adjusted_purchase_daily with(security_invoker=true) as
 select store_id,delivery_date as day,count(*) filter(where lane='purchase') purchase_documents,
 count(*) filter(where lane='return') return_documents,
 sum(net_amount) net_known,sum(tax_amount) tax_known,sum(gross_amount) gross_known,
 bool_and(net_amount is not null) net_complete,bool_and(tax_amount is not null) tax_complete,bool_and(gross_amount is not null) gross_complete
 from (
 select store_id,delivery_date,net_amount,tax_amount,gross_amount,'purchase'::text lane from invoice_transport.purchase_facts
 union all select store_id,delivery_date,net_delta,tax_delta,gross_delta,'return'::text from invoice_transport.adjustment_facts
 ) x group by 1,2;
revoke all on invoice_transport.adjusted_purchase_daily from public,anon,authenticated,service_role;

create view invoice_transport.adjusted_purchase_monthly with(security_invoker=true) as
 select store_id,date_trunc('month',day::timestamp)::date as month,
 sum(purchase_documents) purchase_documents,sum(return_documents) return_documents,
 sum(net_known) net_known,sum(tax_known) tax_known,sum(gross_known) gross_known,
 bool_and(net_complete) net_complete,bool_and(tax_complete) tax_complete,bool_and(gross_complete) gross_complete
 from invoice_transport.adjusted_purchase_daily group by 1,2;
revoke all on invoice_transport.adjusted_purchase_monthly from public,anon,authenticated,service_role;
