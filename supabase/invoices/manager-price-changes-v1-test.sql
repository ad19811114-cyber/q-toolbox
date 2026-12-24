-- Synthetic source and snapshot data only: run this entire transaction together.
begin;
do $test$
declare s uuid:=gen_random_uuid(); o uuid:=gen_random_uuid(); u uuid; p jsonb; other jsonb; n int;
begin
 select user_id into u from public.staff limit 1;
 if u is null then raise exception 'staff fixture required'; end if;
 insert into public.stores(id,name) values(s,'__Q_PRICE_MANAGER_TEST__'),(o,'__Q_PRICE_MANAGER_OTHER__');
 insert into public.staff(store_id,user_id) values(s,u),(o,u);
 insert into public.invoice_image_inbox(store_id,message_id,received_at,image_sha256,storage_path,status)
 select store,x,now(),md5(x||store::text)||md5(x||store::text),'test-only/'||x,'processed'
 from (values(s,'P1'),(s,'P2'),(s,'P3'),(s,'P4'),(s,'P5'),(s,'P6'),(s,'P7'),(s,'P8'),(o,'X1'),(o,'X2')) v(store,x);
 insert into public.invoice_purchases(store_id,message_id,vendor,delivery_date,document_number,category,net_amount,tax_amount,gross_amount,tax_breakdown,line_items,verified_at)
 select store,x,'Synthetic Vendor',d::date,x,'food',a,a/10,a+a/10,'[]'::jsonb,
 jsonb_build_array(jsonb_build_object('code',code,'name',nm,'unit',unit,'rate',10,'quantity',1,'unit_price',a,'amount',a)),now()
 from (values
 (s,'P1','2098-12-31','A','Fictional oil','bottle',100),
 (s,'P2','2099-01-02','A','Fictional oil','bottle',120),
 (s,'P3','2099-01-01','B','Fictional flour','kg',80),
 (s,'P4','2099-01-03','B','Fictional flour','kg',60),
 (s,'P5','2099-01-03','A','Fictional oil','case',900),
 (s,'P6','2099-01-01','C','Fictional rice','kg',100),
 (s,'P7','2099-01-04','C','Fictional rice','kg',110),
 (s,'P8','2099-01-04','C','Fictional rice','kg',120),
 (o,'X1','2099-01-01','A','Fictional oil','bottle',300),
 (o,'X2','2099-01-02','A','Fictional oil','bottle',400)
 ) v(store,x,d,code,nm,unit,a);
 perform invoice_transport.refresh_manager_month_v1(s,'2099-01-01');
 perform invoice_transport.refresh_manager_month_v1(o,'2099-01-01');
 perform invoice_transport.refresh_manager_month_v1(s,'2098-12-01');
 select payload into p from public.invoice_manager_report_v1 where store_id=s and month='2099-01-01';
 if p->'price_changes'->>'total'<>'2' or p->'price_changes'->>'increases'<>'1' or p->'price_changes'->>'decreases'<>'1'
 or p->'price_changes'->'items'->0->>'price_delta'<>'20' or p->'price_changes'->'items'->0->>'prior_date'<>'2098-12-31'
 or p->'price_changes'->'items'->1->>'price_delta'<>'-20'
 or jsonb_array_length(p->'price_changes'->'items')<>2 or p->'statement_close'->>'total'<>'0'
 then raise exception 'price aggregation or previous section failed'; end if;
 select payload into other from public.invoice_manager_report_v1 where store_id=o and month='2099-01-01';
 if other->'price_changes'->>'total'<>'1' or other->'price_changes'->'items'->0->>'price_delta'<>'100' then raise exception 'other store isolation failed'; end if;
 select payload into other from public.invoice_manager_report_v1 where store_id=s and month='2098-12-01';
 if other->'price_changes'->>'total'<>'0' or other->'price_changes'->'items'<>'[]'::jsonb then raise exception 'month boundary failed'; end if;
 if has_table_privilege('anon','public.invoice_manager_report_v1','select') or has_table_privilege('authenticated','public.invoice_manager_report_v1','insert') or has_function_privilege('authenticated','invoice_transport.refresh_manager_month_v1(uuid,date)','execute') then raise exception 'privileges widened'; end if;
 perform set_config('request.jwt.claims',jsonb_build_object('sub',u,'role','authenticated','is_anonymous',false)::text,true);
 perform set_config('request.jwt.claim.sub',u::text,true);
 execute 'set local role authenticated';
 select count(*) into n from public.invoice_manager_report_v1 where store_id in(s,o);
 if n<>0 then raise exception 'staff without manager authorization allowed'; end if;
 execute 'reset role';
 insert into public.invoice_report_managers_v1(store_id,user_id) values(s,u);
 execute 'set local role authenticated';
 select count(*) into n from public.invoice_manager_report_v1 where store_id in(s,o);
 if n<>2 or exists(select 1 from public.invoice_manager_report_v1 where store_id=o) then raise exception 'manager scope failed'; end if;
 execute 'reset role';
end $test$;
rollback;
select 'PASS: price direction, prior month, unit mismatch, ambiguity, isolation, old sections, RLS' result;
