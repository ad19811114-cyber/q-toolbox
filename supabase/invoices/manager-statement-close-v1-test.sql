
begin;
do $test$
declare s uuid:=gen_random_uuid(); other_s uuid:=gen_random_uuid(); v text; n integer; r record; p_before numeric; u uuid; data jsonb;
begin
 insert into public.stores(id,name) values(s,'__Q_TEST_STATEMENT__'),(other_s,'__Q_TEST_OTHER__');
 insert into public.invoice_image_inbox(store_id,message_id,received_at,image_sha256,storage_path,status)
 select s,x,now(),md5(x)||md5(x),'test-only/'||x,case when x in('P1','P2','N1') then 'processed' else 'received' end
 from unnest(array['P1','P2','N1','S1','S2','S3','S4']) x;
 insert into public.invoice_image_inbox(store_id,message_id,received_at,image_sha256,storage_path,status)
 values(other_s,'P1',now(),md5('P1')||md5('P1'),'test-only/OX','processed');
 insert into public.invoice_purchases(store_id,message_id,vendor,delivery_date,document_number,category,net_amount,tax_amount,gross_amount,tax_breakdown,line_items,verified_at)
 values(s,'P1','Synthetic Vendor','2099-01-01','P1','food',100,10,110,'[]','[]',now()),
 (s,'P2','Synthetic Vendor','2099-01-02','P2','food',120,12,132,'[]','[]',now()),
 (other_s,'P1','Synthetic Vendor','2099-01-01','P1','food',999,99,1098,'[]','[]',now());
 insert into invoice_transport.net_only_purchases(store_id,message_id,vendor_key,vendor,delivery_date,document_number,net_amount,line_items)
 values(s,'N1','synthetic-net','Synthetic Net','2099-01-02','N1',300,'[]');
 select sum(net_amount) into p_before from invoice_transport.purchase_facts where store_id=s;
 v:=invoice_transport.stage_supplier_statement_v1(s,'S1','wrong','Synthetic Vendor','S1','2099-02-01','2099-01-01','2099-01-31','net',220,true);
 if v<>'NOT_FOUND' then raise exception 'wrong hash accepted'; end if;
 v:=invoice_transport.stage_supplier_statement_v1(other_s,'S1',md5('S1')||md5('S1'),'Synthetic Vendor','S1','2099-02-01','2099-01-01','2099-01-31','net',220,true);
 if v<>'NOT_FOUND' then raise exception 'other store accepted'; end if;
 v:=invoice_transport.stage_supplier_statement_v1(s,'S1',md5('S1')||md5('S1'),'Synthetic Vendor','S1','2099-02-01','2099-01-01','2099-01-31','net',220,false);
 if v<>'INVALID_EVIDENCE' then raise exception 'unverified statement accepted'; end if;
 v:=invoice_transport.stage_supplier_statement_v1(s,'S1',md5('S1')||md5('S1'),'Synthetic Vendor','S1','2099-02-01','2099-01-01','2099-01-31','net',220,true);
 if v<>'STAGED' then raise exception 'stage failed: %',v; end if;
 if invoice_transport.stage_supplier_statement_v1(s,'S1',md5('S1')||md5('S1'),'Synthetic Vendor','S1','2099-02-01','2099-01-01','2099-01-31','net',220,true)<>'ALREADY_STAGED' then raise exception 'replay failed'; end if;
 if invoice_transport.stage_supplier_statement_v1(s,'S1',md5('S1')||md5('S1'),'Synthetic Vendor','S1','2099-02-01','2099-01-01','2099-01-31','net',221,true)<>'CONFLICT_EXISTING' then raise exception 'changed evidence overwritten'; end if;
 select * into r from invoice_transport.supplier_statement_reconciliation_v1 where store_id=s and message_id='S1';
 if r.difference<>0 or r.purchase_documents<>2 or r.calculation_status<>'amount_match_candidate' or r.review_status<>'amount_match_needs_source_review' or not r.not_payment_approval then raise exception 'match, review gate, or tenant isolation failed'; end if;
 v:=invoice_transport.stage_supplier_statement_v1(s,'S2',md5('S2')||md5('S2'),'Synthetic Vendor','S2','2099-02-01','2099-01-01','2099-01-31','gross',242,true);
 if v<>'CONFLICT_REVIEW' then raise exception 'overlapping statement accepted'; end if;
 v:=invoice_transport.stage_supplier_statement_v1(s,'S3',md5('S3')||md5('S3'),'Synthetic Net','S3','2099-02-01','2099-01-01','2099-01-31','gross',330,true);
 if v<>'STAGED' then raise exception 'incomplete basis evidence not retained'; end if;
 select * into r from invoice_transport.supplier_statement_reconciliation_v1 where store_id=s and message_id='S3';
 if r.calculation_status<>'incomplete_basis' or r.difference is not null then raise exception 'unknown amount incorrectly inferred'; end if;
 v:=invoice_transport.stage_supplier_statement_v1(s,'S4',md5('S4')||md5('S4'),'Synthetic Vendor','S4','2099-03-01','2099-02-01','2099-02-28','net',0,true);
 if v<>'STAGED' then raise exception 'nonoverlap rejected'; end if;
 select count(*) into n from invoice_transport.supplier_statements_v1 where store_id=s;
 if n<>3 or (select sum(net_amount) from invoice_transport.purchase_facts where store_id=s) is distinct from p_before
 or (select count(*) from public.invoice_image_inbox where store_id=s and status='review')<>4
 then raise exception 'duplicate, queue, or purchase mutation'; end if;
 if exists(select 1 from unnest(array['anon','authenticated','service_role']) role
 where has_schema_privilege(role,'invoice_transport','USAGE')
 or has_table_privilege(role,'invoice_transport.supplier_statements_v1','SELECT')
 or has_table_privilege(role,'invoice_transport.supplier_statement_reconciliation_v1','SELECT')
 or has_function_privilege(role,'invoice_transport.stage_supplier_statement_v1(uuid,text,text,text,text,date,date,date,text,bigint,boolean)','EXECUTE'))
 then raise exception 'private ledger permissions regression'; end if;
 perform invoice_transport.refresh_manager_month_v1(s,'2099-01-01');
 perform invoice_transport.refresh_manager_month_v1(s,'2099-02-01');
 perform invoice_transport.refresh_manager_month_v1(other_s,'2099-01-01');
 select payload into data from public.invoice_manager_report_v1 where store_id=s and month='2099-01-01';
 if data->'statement_close'->>'total' is distinct from '2' or jsonb_array_length(data->'statement_close'->'items')<>2
 or data->'queue'->>'review_unresolved' is distinct from '1'
 or not exists(select 1 from jsonb_array_elements(data->'statement_close'->'items') x where x->>'document_number'='S1' and x->>'difference'='0' and x->>'not_payment_approval'='true')
 or not exists(select 1 from jsonb_array_elements(data->'statement_close'->'items') x where x->>'document_number'='S3' and x->'difference'='null'::jsonb and x->>'review_status'='incomplete_basis')
 then raise exception 'statement snapshot incorrect: %',data; end if;
 select payload into data from public.invoice_manager_report_v1 where store_id=s and month='2099-02-01';
 if data->'statement_close'->>'total' is distinct from '1' or data->'statement_close'->'items'->0->>'review_status' is distinct from 'no_purchase_records'
 then raise exception 'closing month / no purchases incorrect'; end if;
 select payload into data from public.invoice_manager_report_v1 where store_id=other_s and month='2099-01-01';
 if data->'statement_close'->>'total' is distinct from '0' then raise exception 'cross-store data'; end if;
 select user_id into u from public.staff limit 1;
 if u is null then raise exception 'staff fixture required'; end if;
 insert into public.staff(store_id,user_id) values(s,u),(other_s,u);
 perform set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated','is_anonymous',false)::text,true);
 perform set_config('request.jwt.claim.sub',u::text,true);
 execute 'set local role authenticated';
 select count(*) into n from public.invoice_manager_report_v1 where store_id in(s,other_s);
 if n<>0 then raise exception 'non-manager access'; end if;
 execute 'reset role';
 insert into public.invoice_report_managers_v1(store_id,user_id) values(s,u);
 execute 'set local role authenticated';
 select count(*) into n from public.invoice_manager_report_v1 where store_id in(s,other_s);
 if n<>2 or exists(select 1 from public.invoice_manager_report_v1 where store_id=other_s) then raise exception 'manager scope failure'; end if;
 execute 'reset role';
 perform set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated','is_anonymous',true)::text,true);
 execute 'set local role authenticated';
 if exists(select 1 from public.invoice_manager_report_v1 where store_id=s) then raise exception 'anonymous manager access'; end if;
 execute 'reset role';
end $test$;
select 'statement snapshot / ledger / RLS passed' as result;
rollback;
