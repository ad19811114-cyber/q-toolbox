begin;
do $test$
declare
 s uuid:=gen_random_uuid(); other_s uuid:=gen_random_uuid(); r jsonb; n int;
begin
 insert into public.stores(id,name) values(s,'__Q_TEST_RECONCILE__'),(other_s,'__Q_TEST_OTHER_STORE__');
 insert into public.invoice_image_inbox(store_id,message_id,received_at,image_sha256,storage_path,status)
 select s,x,now(),md5(x)||md5(x),'test-only/'||x,'processed'
 from unnest(array['P1','P2','R1','N1','G1','P3','P4','E1','P5']) x;
 insert into public.invoice_image_inbox(store_id,message_id,received_at,image_sha256,storage_path,status)
 values(other_s,'OX',now(),md5('OX')||md5('OX'),'test-only/OX','processed');
 insert into public.invoice_purchases(store_id,message_id,vendor,delivery_date,document_number,category,net_amount,tax_amount,gross_amount,tax_breakdown,line_items,verified_at)
 values
 (s,'P1','Synthetic Vendor','2099-01-01','P1','food',100,10,110,'[]','[{"name":"Item","code":"A","unit":"kg","rate":10,"quantity":1,"unit_price":100,"amount":100}]',now()),
 (s,'P2','Synthetic Vendor','2099-01-02','P2','food',120,12,132,'[]','[{"name":"Item","code":"A","unit":"kg","rate":10,"quantity":1,"unit_price":120,"amount":120}]',now()),
 (other_s,'OX','Synthetic Vendor','2099-01-01','OX','food',999,100,1099,'[]','[{"name":"Item","code":"A","unit":"kg","rate":10,"quantity":1,"unit_price":999,"amount":999}]',now());
 insert into invoice_transport.document_exceptions(store_id,message_id,kind,vendor,event_day,document_number,lines,state,original_message_id,original_document_number,original_delivery_date,basis,credit_net,credit_tax,credit_gross,verified_at)
 values(s,'R1','return','Synthetic Vendor','2099-01-03','R1','[]','credit_verified','P2','P2','2099-01-02','full',20,2,22,now());
 insert into invoice_transport.net_only_purchases(store_id,message_id,vendor_key,vendor,delivery_date,document_number,net_amount,line_items,verified_at)
 values(s,'N1','synthetic-net','Synthetic Net','2099-01-02','N1',300,'[{"name":"Other","code":"N","unit":"pc","rate":10,"quantity":1,"unit_price":300,"printed_amount":300}]',now());
 insert into invoice_transport.gross_only_purchases(store_id,message_id,vendor,delivery_date,document_number,gross_amount,line_items,verified_at)
 values(s,'G1','アスクル','2099-01-02','G1',550,'[{"name":"Other","code":"G","unit":"pc","rate":10,"quantity":1,"printed_unit_price":550,"printed_amount":550}]',now());
 r:=invoice_transport.reconcile_supplier_statement_v1(s,'Synthetic Vendor','2099-01-01','2099-01-31','net',200);
 if r->>'status'<>'amount_match_candidate' or (r->>'difference')::numeric<>0 or (r->>'known_credit_delta')::numeric<>-20 or (r->>'purchase_documents')::int<>2 then raise exception 'net/credit/store isolation failed: %',r; end if;
 r:=invoice_transport.reconcile_supplier_statement_v1(s,'Synthetic Vendor','2099-01-01','2099-01-31','gross',230);
 if r->>'status'<>'difference_candidate' or (r->>'difference')::numeric<>10 then raise exception 'gross difference failed: %',r; end if;
 r:=invoice_transport.reconcile_supplier_statement_v1(s,'Synthetic Vendor','2099-01-01','2099-01-02','net',220);
 if r->>'status'<>'amount_match_candidate' or (r->>'verified_credit_documents')::int<>0 then raise exception 'period boundaries failed: %',r; end if;
 r:=invoice_transport.reconcile_supplier_statement_v1(s,'Synthetic Net','2099-01-01','2099-01-31','gross',330);
 if r->>'status'<>'incomplete_basis' or r->'difference'<>'null'::jsonb then raise exception 'net only/gross comparison must not infer: %',r; end if;
 r:=invoice_transport.reconcile_supplier_statement_v1(s,'アスクル','2099-01-01','2099-01-31','net',500);
 if r->>'status'<>'incomplete_basis' or r->'difference'<>'null'::jsonb then raise exception 'gross only/net comparison must not infer: %',r; end if;
 r:=invoice_transport.reconcile_supplier_statement_v1(s,'Nonexistent Vendor','2099-01-01','2099-01-31','net',0);
 if r->>'status'<>'no_purchase_records' then raise exception 'empty vendor failed: %',r; end if;
 select count(*) into n from invoice_transport.purchase_price_changes_v1 where store_id=s and product_code='A' and previous_price=100 and current_price=120 and change_pct=20;
 if n<>1 then raise exception 'unit price candidate/tenant isolation failed'; end if;
 insert into public.invoice_purchases(store_id,message_id,vendor,delivery_date,document_number,category,net_amount,tax_amount,gross_amount,tax_breakdown,line_items,verified_at)
 values
 (s,'P3','Synthetic Vendor','2099-01-02','P3','food',130,13,143,'[]','[{"name":"Item","code":"A","unit":"kg","rate":10,"quantity":1,"unit_price":130,"amount":130}]',now()),
 (s,'P4','Synthetic Vendor','2099-01-03','P4','food',900,90,990,'[]','[{"name":"Item","code":"A","unit":"case","rate":10,"quantity":1,"unit_price":900,"amount":900}]',now());
 select count(*) into n from invoice_transport.purchase_price_changes_v1 where store_id=s and product_code='A';
 if n<>0 then raise exception 'ambiguous same-day prices or mismatched unit were compared'; end if;
 begin
  insert into public.invoice_purchases(store_id,message_id,vendor,delivery_date,document_number,category,net_amount,tax_amount,gross_amount,tax_breakdown,line_items,verified_at)
  values(s,'P5','Synthetic Vendor','2099-01-01','P1','food',110,11,121,'[]','[{"name":"Item","code":"A","rate":10,"quantity":1,"unit_price":110,"amount":110}]',now());
  raise exception 'duplicate document accepted';
 exception when unique_violation then null;
 end;
 insert into public.invoice_purchases(store_id,message_id,vendor,delivery_date,document_number,category,net_amount,tax_amount,gross_amount,tax_breakdown,line_items,verified_at)
 values(s,'P5','Synthetic Vendor','2099-01-01','P5','food',110,11,121,'[]','[{"name":"Item","code":"A","rate":10,"quantity":1,"unit_price":110,"amount":110}]',now());
 select count(*) into n from invoice_transport.purchase_price_observations_v1 where store_id=s and message_id='P5';
 if n<>0 then raise exception 'missing unit was accepted'; end if;
 insert into invoice_transport.document_exceptions(store_id,message_id,kind,vendor,event_day,document_number,lines,state)
 values(s,'E1','shortage','Synthetic Vendor','2099-01-02','E1','[]','notice_ready');
 r:=invoice_transport.reconcile_supplier_statement_v1(s,'Synthetic Vendor','2099-01-01','2099-01-31','net',1230);
 if r->>'status'<>'needs_review' or (r->>'pending_exceptions')::int<>1 then raise exception 'pending exception not flagged: %',r; end if;
 begin
  perform invoice_transport.reconcile_supplier_statement_v1(s,'Synthetic Vendor','2099-01-01','2099-01-31','guess',0);
  raise exception 'invalid basis was accepted';
 exception when raise_exception then
  if sqlerrm='invalid basis was accepted' then raise; end if;
 end;
end $test$;
rollback;
select 'PASS: credit, difference, period, tax basis, empty, price, same-day ambiguity, unit, pending, duplicate, missing unit, invalid params and store isolation' result;
