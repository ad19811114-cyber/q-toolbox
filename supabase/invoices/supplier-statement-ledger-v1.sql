
-- Private, append-only statement evidence. Never creates a purchase or approves payment.
create table invoice_transport.supplier_statements_v1 (
 store_id uuid not null,
 message_id text not null,
 vendor text not null check(length(btrim(vendor)) between 1 and 200),
 document_number text not null check(length(btrim(document_number)) between 1 and 200),
 issue_day date not null,
 period_start date not null,
 period_end date not null check(period_end>=period_start and period_end-period_start<=366),
 basis text not null check(basis in ('net','gross')),
 statement_amount bigint not null check(statement_amount>=0),
 recorded_at timestamptz not null default now(),
 primary key(store_id,message_id),
 unique(store_id,vendor,issue_day,document_number),
 unique(store_id,vendor,period_start,period_end,basis),
 foreign key(store_id,message_id) references public.invoice_image_inbox(store_id,message_id)
);
alter table invoice_transport.supplier_statements_v1 enable row level security;
revoke all on invoice_transport.supplier_statements_v1 from public,anon,authenticated,service_role;
create function invoice_transport.stage_supplier_statement_v1(
 p_store uuid,p_message text,p_sha text,p_vendor text,p_number text,p_issue_day date,
 p_start date,p_end date,p_basis text,p_amount bigint,p_source_verified boolean
) returns text language plpgsql security invoker set search_path='' as $fn$
declare v_vendor text:=nullif(btrim(p_vendor),''); v_number text:=nullif(btrim(p_number),'');
 v_existing record; v_status text; v_canonical text;
begin
 if p_store is null or nullif(btrim(p_message),'') is null or nullif(btrim(p_sha),'') is null
 or p_source_verified is distinct from true or v_vendor is null or length(v_vendor)>200
 or v_number is null or length(v_number)>200 or p_issue_day is null or p_start is null or p_end is null
 or p_end<p_start or p_end-p_start>366 or p_basis is null or p_basis not in ('net','gross')
 or p_amount is null or p_amount<0 then return 'INVALID_EVIDENCE'; end if;
 select status into v_status from public.invoice_image_inbox where store_id=p_store and message_id=p_message
 and image_sha256=p_sha for update;
 if not found then return 'NOT_FOUND'; end if;
 select min(canonical_vendor) into v_canonical from invoice_transport.net_only_vendor_basis
 where store_id=p_store and observed_vendor=v_vendor having count(distinct canonical_vendor)=1;
 v_vendor:=coalesce(v_canonical,case when v_vendor='ASKUL' then 'アスクル' else v_vendor end);
 select * into v_existing from invoice_transport.supplier_statements_v1 where store_id=p_store and message_id=p_message;
 if found then
   if row(v_existing.vendor,v_existing.document_number,v_existing.issue_day,v_existing.period_start,v_existing.period_end,v_existing.basis,v_existing.statement_amount)
   is not distinct from row(v_vendor,v_number,p_issue_day,p_start,p_end,p_basis,p_amount) then return 'ALREADY_STAGED'; end if;
   return 'CONFLICT_EXISTING';
 end if;
 if v_status<>'received' or exists(select 1 from invoice_transport.purchase_facts where store_id=p_store and message_id=p_message)
 or exists(select 1 from invoice_transport.document_exceptions where store_id=p_store and message_id=p_message)
 or exists(select 1 from invoice_transport.review where store_id=p_store and message_id=p_message)
 then return 'NOT_PENDING'; end if;
 -- Serialize statements for the vendor in this store. Overlapping statements are held, including basis changes.
 perform pg_advisory_xact_lock(hashtextextended(p_store::text||':'||v_vendor,0));
 if exists(select 1 from invoice_transport.supplier_statements_v1 where store_id=p_store and vendor=v_vendor
   and ((issue_day=p_issue_day and document_number=v_number) or period_start<=p_end and period_end>=p_start))
 then
   insert into invoice_transport.review(store_id,message_id,delivery_date,reason,observations)
   values(p_store,p_message,p_issue_day,'statement_conflict_candidate',
     jsonb_build_object('vendor',v_vendor,'number',v_number,'issue_day',p_issue_day,'period_start',p_start,'period_end',p_end,
      'basis',p_basis,'statement_amount',p_amount,'source_verified',true));
   update public.invoice_image_inbox set status='review' where store_id=p_store and message_id=p_message and status='received';
   return 'CONFLICT_REVIEW';
 end if;
 insert into invoice_transport.supplier_statements_v1(store_id,message_id,vendor,document_number,issue_day,period_start,period_end,basis,statement_amount)
 values(p_store,p_message,v_vendor,v_number,p_issue_day,p_start,p_end,p_basis,p_amount);
 insert into invoice_transport.review(store_id,message_id,delivery_date,reason,observations)
 values(p_store,p_message,p_issue_day,'statement_recorded',
 jsonb_build_object('vendor',v_vendor,'number',v_number,'period_start',p_start,'period_end',p_end,'basis',p_basis,'source_verified',true));
 update public.invoice_image_inbox set status='review' where store_id=p_store and message_id=p_message and status='received';
 return 'STAGED';
end $fn$;
revoke all on function invoice_transport.stage_supplier_statement_v1(uuid,text,text,text,text,date,date,date,text,bigint,boolean) from public,anon,authenticated,service_role;
-- Compare dynamically; the stored statement never changes if later deliveries or returns are added.
create view invoice_transport.supplier_statement_reconciliation_v1 with (security_invoker=true) as
select st.store_id,st.message_id,st.vendor,st.document_number,st.issue_day,st.period_start,st.period_end,
 st.basis,st.statement_amount,st.recorded_at,
 r.result->>'status' calculation_status,
 (r.result->>'purchase_documents')::bigint purchase_documents,
 (r.result->>'verified_credit_documents')::bigint verified_credit_documents,
 (r.result->>'unknown_amount_documents')::bigint unknown_amount_documents,
 (r.result->>'known_adjusted')::numeric known_adjusted,
 (r.result->>'difference')::numeric difference,
 (r.result->>'pending_exceptions')::bigint pending_exceptions,
 (r.result->>'duplicate_or_missing_number_groups')::bigint duplicate_or_missing_number_groups,
 u.unresolved_images,
 case when r.result->>'status'='amount_match_candidate' and u.unresolved_images>0 then 'amount_match_needs_source_review'
      else r.result->>'status' end review_status,
 true not_payment_approval
from invoice_transport.supplier_statements_v1 st
cross join lateral (select invoice_transport.reconcile_supplier_statement_v1(st.store_id,st.vendor,st.period_start,st.period_end,st.basis,st.statement_amount) result) r
cross join lateral (
  select count(*) unresolved_images from public.invoice_image_inbox i
  left join invoice_transport.review v using(store_id,message_id)
  where i.store_id=st.store_id and i.status<>'processed'
    and not exists(select 1 from invoice_transport.purchase_facts f where f.store_id=i.store_id and f.message_id=i.message_id)
    and not exists(select 1 from invoice_transport.adjustment_facts a where a.store_id=i.store_id and a.message_id=i.message_id)
    and not exists(select 1 from invoice_transport.supplier_statements_v1 ss where ss.store_id=i.store_id and ss.message_id=i.message_id)
    and v.reason is distinct from 'duplicate'
    and (v.delivery_date is null or v.delivery_date between st.period_start and st.period_end
         or v.reason='statement_conflict_candidate')
) u;
revoke all on invoice_transport.supplier_statement_reconciliation_v1 from public,anon,authenticated,service_role;
