-- Owner-only checks. Synthetic records are rolled back inside a subtransaction.
do $$
declare s uuid; m text:=gen_random_uuid()::text; h text:=encode(sha256(convert_to(m,'UTF8')),'hex');
 l jsonb:='[{"code":"fixture","amount":100,"rate":10}]';
 r jsonb:='[{"rate":10,"net":100,"tax":10}]';
begin
 if has_schema_privilege('anon','invoice_transport','usage') or has_schema_privilege('authenticated','invoice_transport','usage') then raise exception 'schema access'; end if;
 select store_id into strict s from public.invoice_image_inbox limit 1;
 begin
 insert into public.invoice_image_inbox(store_id,message_id,image_sha256,storage_path,status)
 values(s,m,h,s::text||'/'||h,'received');
 if invoice_transport.post(s,m,repeat('0',64),'fixture',current_date,m,'drink',100,10,110,l,r) then raise exception 'wrong hash'; end if;
 begin
 perform invoice_transport.post(s,m,h,'fixture',current_date,m,'drink',100,10,111,l,r);
 raise exception 'bad total accepted';
 exception when raise_exception then if sqlerrm<>'invalid document totals' then raise; end if; end;
 if not invoice_transport.post(s,m,h,'fixture',current_date,m,'drink',100,10,110,l,r) then raise exception 'insert failed'; end if;
 if invoice_transport.post(s,m,h,'fixture',current_date,m,'drink',100,10,110,l,r) then raise exception 'replay'; end if;
 if not exists(select 1 from invoice_transport.compare_sheet(s,current_date,'fixture','税込',110) where result='MATCH') then raise exception 'sheet'; end if;
 raise exception sqlstate 'ZX001' using message='undo fixtures';
 exception when sqlstate 'ZX001' then null; end;
 if exists(select from public.invoice_image_inbox where message_id=m) then raise exception 'fixture leaked'; end if;
end $$;
select 'ok' as test;