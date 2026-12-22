begin;
do $test$
declare s uuid:=gen_random_uuid(); o uuid:=gen_random_uuid(); u uuid; data jsonb; n int;
begin
 select user_id into u from public.staff limit 1;
 if u is null then raise exception 'staff fixture required'; end if;
 insert into public.stores(id,name) values(s,'__Q_MANAGER_TEST__'),(o,'__Q_MANAGER_OTHER__');
 insert into public.staff(store_id,user_id) values(s,u),(o,u);
 insert into public.invoice_image_inbox(store_id,message_id,received_at,image_sha256,storage_path,status)
 select s,x,now(),md5(x)||md5(x),'test-only/'||x,case when x='PENDING' then 'received' else 'processed' end
 from unnest(array['P1','P2','R1','N1','G1','PENDING','NEXT']) x;
 insert into public.invoice_purchases(store_id,message_id,vendor,delivery_date,document_number,category,net_amount,tax_amount,gross_amount,tax_breakdown,line_items,verified_at)
 values(s,'P1','Synthetic Vendor','2099-01-01','P1','food',100,10,110,'[]','[]',now()),
 (s,'P2','Synthetic Vendor','2099-01-02','P2','food',120,12,132,'[]','[]',now()),
 (s,'NEXT','Synthetic Vendor','2099-02-01','NEXT','food',999,100,1099,'[]','[]',now());
 insert into invoice_transport.document_exceptions(store_id,message_id,kind,vendor,event_day,document_number,lines,state,original_message_id,original_document_number,original_delivery_date,basis,credit_net,credit_tax,credit_gross,verified_at)
 values(s,'R1','return','Synthetic Vendor','2099-01-03','R1','[]','credit_verified','P2','P2','2099-01-02','full',20,2,22,now());
 insert into invoice_transport.net_only_purchases(store_id,message_id,vendor_key,vendor,delivery_date,document_number,net_amount,line_items,verified_at)
 values(s,'N1','synthetic-net','Synthetic Net','2099-01-02','N1',300,'[]',now());
 insert into invoice_transport.gross_only_purchases(store_id,message_id,vendor,delivery_date,document_number,gross_amount,line_items,verified_at)
 values(s,'G1','アスクル','2099-01-02','G1',550,'[]',now());
 perform invoice_transport.refresh_manager_month_v1(s,'2099-01-01');
 perform invoice_transport.refresh_manager_month_v1(o,'2099-01-01');
 select payload into data from public.invoice_manager_report_v1 where store_id=s and month='2099-01-01';
 if data->'summary'->>'net_known'<>'500' or data->'summary'->>'gross_known'<>'770'
 or data->'summary'->>'tax_known'<>'20' or data->'summary'->>'purchase_documents'<>'4' or data->'summary'->>'return_documents'<>'1'
 or data->'summary'->>'net_complete'<>'false' or data->'summary'->>'gross_complete'<>'false' or data->'summary'->>'tax_complete'<>'false'
 or jsonb_array_length(data->'days')<>3 or data->'queue'->>'received'<>'1' then raise exception 'summary failed: %',data; end if;
 select payload into data from public.invoice_manager_report_v1 where store_id=o;
 if data->'summary' is distinct from 'null'::jsonb or data->'days'<>'[]'::jsonb then raise exception 'empty failed'; end if;
 if has_table_privilege('anon','public.invoice_manager_report_v1','select') or has_table_privilege('authenticated','public.invoice_manager_report_v1','insert')
 or has_table_privilege('authenticated','public.invoice_report_managers_v1','insert') or has_function_privilege('authenticated','invoice_transport.refresh_manager_month_v1(uuid,date)','execute') then raise exception 'unexpected privilege'; end if;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated','is_anonymous',false)::text,true);
 perform set_config('request.jwt.claim.sub',u::text,true);
 execute 'set local role authenticated';
 select count(*) into n from public.invoice_manager_report_v1 where store_id in(s,o);
 if n<>0 then raise exception 'staff allowed'; end if;
 execute 'reset role';
 insert into public.invoice_report_managers_v1(store_id,user_id) values(s,u);
 execute 'set local role authenticated';
 select count(*) into n from public.invoice_manager_report_v1 where store_id in(s,o);
 if n<>1 or not exists(select 1 from public.invoice_manager_report_v1 where store_id=s) then raise exception 'isolation failed'; end if;
 execute 'reset role';
 perform set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated','is_anonymous',true)::text,true);
 execute 'set local role authenticated';
 if exists(select 1 from public.invoice_manager_report_v1 where store_id=s) then raise exception 'anonymous identity allowed'; end if;
 execute 'reset role';
 delete from public.staff where store_id=s and user_id=u;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated','is_anonymous',false)::text,true);
 execute 'set local role authenticated';
 if exists(select 1 from public.invoice_manager_report_v1 where store_id=s) then raise exception 'revoked staff allowed'; end if;
 execute 'reset role';
end $test$;
rollback;
select 'PASS: totals, unknown tax/gross/net, dates, empty, queue, ACL and revocation' result;