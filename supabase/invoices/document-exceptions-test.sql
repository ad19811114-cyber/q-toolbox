-- Transactional synthetic test; no real stores, notices or photos.
begin;
do $test$
declare s uuid:=gen_random_uuid(); s2 uuid:=gen_random_uuid(); d date:=date '2099-01-01'; m text; h text; got text; r record;
begin
 insert into public.stores(id,name) values(s,'Q TEST EXCEPTION ROLLBACK'),(s2,'Q TEST SECOND STORE ROLLBACK');
 foreach m in array array['orig1','orig2','short','badshort','return1','return2','return3','return4','dup','correction'] loop
  h:=encode(sha256(convert_to(m,'UTF8')),'hex');
  insert into public.invoice_image_inbox(store_id,message_id,image_sha256,storage_path,status,received_at)
  values(s,m,h,s::text||'/'||h,'received',now());
 end loop;
 if not invoice_transport.post(s,'orig1',encode(sha256(convert_to('orig1','UTF8')),'hex'),'TEST-VENDOR',d,'O1','food',1000,100,1100,
  '[{"code":"A","name":"TEST_A","amount":600,"quantity":6,"unit":"個","rate":10},{"code":"B","amount":400,"quantity":4,"unit":"個","rate":10}]',
  '[{"rate":10,"net":1000,"tax":100}]') then raise exception 'original 1 setup failed'; end if;
 if not invoice_transport.post(s,'orig2',encode(sha256(convert_to('orig2','UTF8')),'hex'),'TEST-VENDOR',d,'O2','food',100,10,110,
  '[{"code":"C","amount":100,"quantity":1,"unit":"個","rate":10}]','[{"rate":10,"net":100,"tax":10}]')
  then raise exception 'original 2 setup failed'; end if;
 got:=invoice_transport.stage_document_exception(s,'short',encode(sha256(convert_to('short','UTF8')),'hex'),'shortage','TEST-VENDOR',d,'S1',
  '[{"name":"TEST_A","unit":"個","ordered_quantity":5,"delivered_quantity":3,"missing_quantity":2}]',true);
 if got<>'NOTICE_READY' then raise exception 'shortage expected notice_ready got %',got; end if;
 got:=invoice_transport.stage_document_exception(s,'badshort',encode(sha256(convert_to('badshort','UTF8')),'hex'),'shortage','TEST-VENDOR',d,'S2',
  '[{"name":"TEST_A","unit":"個","ordered_quantity":5,"delivered_quantity":3,"missing_quantity":1}]',true);
 if got<>'REVIEW' then raise exception 'bad shortage should review got %',got; end if;
 got:=invoice_transport.stage_document_exception(s,'dup',encode(sha256(convert_to('dup','UTF8')),'hex'),'shortage','TEST-VENDOR',d,'S1','[]',true);
 if got<>'DUPLICATE_CANDIDATE' then raise exception 'duplicate expected %',got; end if;
 got:=invoice_transport.stage_document_exception(s,'short',encode(sha256(convert_to('short','UTF8')),'hex'),'shortage','TEST-VENDOR',d,'S1','[]',true);
 if got<>'NOT_PENDING' then raise exception 'duplicate message expected %',got; end if;
 got:=invoice_transport.stage_document_exception(s,'correction',encode(sha256(convert_to('correction','UTF8')),'hex'),'correction','TEST-VENDOR',d,'C1','[]',true);
 if got<>'REVIEW' then raise exception 'correction should review got %',got; end if;
 got:=invoice_transport.stage_document_exception(s,'return1',encode(sha256(convert_to('return1','UTF8')),'hex'),'return','TEST-VENDOR',d,'R1',
  '[{"code":"A","amount":200,"quantity":2,"unit":"個","rate":10}]',true);
 if got<>'REVIEW' then raise exception 'return staged expected review %',got; end if;
 if invoice_transport.post(s,'return1',encode(sha256(convert_to('return1','UTF8')),'hex'),'TEST-VENDOR',d,'R1','food',200,20,220,
  '[{"code":"A","amount":200,"rate":10}]','[{"rate":10,"net":200,"tax":20}]') then raise exception 'return posted to normal lane'; end if;
 got:=invoice_transport.verify_partial_return(s,'return1','orig1','O1',d,200,10,210,true,true);
 if got<>'TAX_MISMATCH' then raise exception 'incorrect tax expected rejection %',got; end if;
 got:=invoice_transport.verify_partial_return(s,'return1','orig1','O1',d,200,20,220,false,true);
 if got<>'EVIDENCE_REQUIRED' then raise exception 'unverified evidence expected rejection %',got; end if;
 got:=invoice_transport.verify_partial_return(s2,'return1','orig1','O1',d,200,20,220,true,true);
 if got<>'ORIGINAL_REQUIRED' then raise exception 'other store should reject %',got; end if;
 got:=invoice_transport.verify_partial_return(s,'return1','orig1','O1',d,200,20,220,true,true);
 if got<>'CREDIT_VERIFIED' then raise exception 'valid partial return expected %',got; end if;
 got:=invoice_transport.verify_partial_return(s,'return1','orig1','O1',d,200,20,220,true,true);
 if got<>'ALREADY_VERIFIED' then raise exception 'double credit expected denial %',got; end if;
 got:=invoice_transport.stage_document_exception(s,'return2',encode(sha256(convert_to('return2','UTF8')),'hex'),'return','TEST-VENDOR',d,'R2',
  '[{"code":"A","amount":500,"quantity":5,"unit":"個","rate":10}]',true);
 if got<>'REVIEW' then raise exception 'return2 staging %',got; end if;
 got:=invoice_transport.verify_partial_return(s,'return2','orig1','O1',d,500,50,550,true,true);
 if got<>'OVER_ITEM_CREDIT' then raise exception 'over quantity expected denial %',got; end if;
 got:=invoice_transport.stage_document_exception(s,'return3',encode(sha256(convert_to('return3','UTF8')),'hex'),'return','TEST-VENDOR',d,'R3',
  '[{"code":"C","amount":100,"quantity":1,"unit":"個","rate":10}]',true);
 if got<>'REVIEW' then raise exception 'return3 staging'; end if;
 got:=invoice_transport.verify_whole_return(s,'return3','orig2','O2',d,100,10,110,true,true);
 if got<>'CREDIT_VERIFIED' then raise exception 'whole return expected approval %',got; end if;
 got:=invoice_transport.stage_document_exception(s,'return4',encode(sha256(convert_to('return4','UTF8')),'hex'),'return','TEST-VENDOR',d,'R4',
  '[{"code":"C","amount":100,"quantity":1,"unit":"個","rate":10}]',true);
 got:=invoice_transport.verify_whole_return(s,'return4','orig2','O2',d,100,10,110,true,true);
 if got<>'ORIGINAL_ALREADY_CREDITED' then raise exception 'whole duplicate expected denial %',got; end if;
 select * into r from invoice_transport.adjusted_purchase_daily where store_id=s and day=d;
 if r.net_known<>800 or r.tax_known<>80 or r.gross_known<>880 or r.purchase_documents<>2 or r.return_documents<>2
   or not r.net_complete or not r.tax_complete or not r.gross_complete then raise exception 'adjusted daily mismatch'; end if;
 select * into r from invoice_transport.adjusted_purchase_monthly where store_id=s and month=d;
 if r.net_known<>800 or r.tax_known<>80 or r.gross_known<>880 or r.return_documents<>2 then raise exception 'adjusted monthly mismatch'; end if;
 select * into r from invoice_transport.report_daily where store_id=s and day=d;
 if r.purchase_net<>1100 then raise exception 'legacy view changed'; end if;
 if (select count(*) from invoice_transport.exception_manager_queue where store_id=s and state='notice_ready')<>1 then raise exception 'only valid shortage should be queued'; end if;
end $test$;
rollback;
select 'PASS: synthetic route, duplicate, return, tax, cross-store, notification and aggregation assertions; rolled back' as result;

-- Synthetic no-tax-basis cases, same transaction rollback.
begin;
do $test$
declare s uuid:=gen_random_uuid(); d date:=date '2099-02-01'; m text; h text; g text; r record;
begin
 insert into public.stores(id,name) values(s,'Q TEST EXCEPTION ROLLBACK');
 foreach m in array array['net-original','gross-original','net-return','gross-return','net-over','gross-tax'] loop
 h:=encode(sha256(convert_to(m,'UTF8')),'hex');
 insert into public.invoice_image_inbox(store_id,message_id,image_sha256,storage_path,status,received_at)
 values(s,m,h,s::text||'/'||h,case when m like '%original' then 'review' else 'received' end,now());
 end loop;
 insert into invoice_transport.net_only_purchases(store_id,message_id,vendor_key,vendor,delivery_date,document_number,net_amount,line_items,verified_at)
 values(s,'net-original','test','TEST-NET',d,'N1',500,'[{"code":"A","quantity":5,"unit":"個","printed_amount":500}]',now());
 insert into invoice_transport.gross_only_purchases(store_id,message_id,vendor,delivery_date,document_number,gross_amount,line_items,verified_at)
 values(s,'gross-original','アスクル',d,'G1',550,'[{"code":"B","quantity":5,"unit":"個","printed_amount":550}]',now());
 g:=invoice_transport.stage_document_exception(s,'net-return',encode(sha256(convert_to('net-return','UTF8')),'hex'),'return','TEST-NET',d,'NR1',
 '[{"code":"A","quantity":1,"unit":"個","amount":100}]',true);
 g:=invoice_transport.verify_partial_return(s,'net-return','net-original','N1',d,100,null,null,true,true);
 if g<>'CREDIT_VERIFIED' then raise exception 'net-only partial return failed %',g; end if;
 g:=invoice_transport.stage_document_exception(s,'gross-return',encode(sha256(convert_to('gross-return','UTF8')),'hex'),'return','アスクル',d,'GR1',
 '[{"code":"B","amount":550}]',true);
 g:=invoice_transport.verify_whole_return(s,'gross-return','gross-original','G1',d,null,null,550,true,true);
 if g<>'CREDIT_VERIFIED' then raise exception 'gross-only full return failed %',g; end if;
 g:=invoice_transport.stage_document_exception(s,'net-over',encode(sha256(convert_to('net-over','UTF8')),'hex'),'return','TEST-NET',d,'NR2',
 '[{"code":"A","quantity":5,"unit":"個","amount":500}]',true);
 g:=invoice_transport.verify_whole_return(s,'net-over','net-original','N1',d,500,null,null,true,true);
 if g<>'ORIGINAL_ALREADY_CREDITED' then raise exception 'whole after partial over-credit not rejected %',g; end if;
 g:=invoice_transport.stage_document_exception(s,'gross-tax',encode(sha256(convert_to('gross-tax','UTF8')),'hex'),'return','アスクル',d,'GR2',
 '[{"code":"B","amount":550}]',true);
 g:=invoice_transport.verify_whole_return(s,'gross-tax','gross-original','G1',d,500,50,550,true,true);
 if g<>'PARTIAL_OR_AMOUNT_MISMATCH' then raise exception 'inferred tax not rejected %',g; end if;
 select * into r from invoice_transport.adjusted_purchase_monthly where store_id=s and month=d;
 if r.net_known<>400 or r.gross_known<>0 or r.tax_known is not null or r.net_complete or r.gross_complete or r.tax_complete or r.return_documents<>2 then raise exception 'unknown tax or amount basis was lost'; end if;
end $test$;
rollback;
select 'PASS: net-only & gross-only return, no tax inference, cumulative full-credit guard; rolled back' as result;