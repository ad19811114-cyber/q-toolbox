-- Run only as a privileged administrator against an explicitly authorized pilot.
-- No real images or persistent writes; the transaction always rolls back on success.
begin;
-- The existing worker's store guard is intentionally preserved. Derive the
-- sole currently authorized store from its constraint without hardcoding it.
do $$
declare
  s uuid;
  h text:=encode(extensions.gen_random_bytes(32),'hex');
  h2 text:=encode(extensions.gen_random_bytes(32),'hex');
  h3 text:=encode(extensions.gen_random_bytes(32),'hex');
  bad text:='app-'||encode(extensions.gen_random_bytes(32),'hex');
  mid text:='app-'||h;
  lineid text:='99'||floor(extract(epoch from clock_timestamp())*1000000)::bigint::text;
  cap text;
begin
  select substring(pg_get_constraintdef(oid) from '[0-9a-f]{8}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{4}-[0-9a-f]{12}')::uuid
    into strict s from pg_constraint where conrelid='invoice_worker.photo_read_grants'::regclass
      and conname='photo_read_grants_store_id_check';
  if s is null or not exists(select 1 from public.stores where id=s) then raise exception 'No authorized pilot'; end if;
  insert into public.invoice_image_inbox(store_id,message_id,image_sha256,storage_path,status)
    values (s,mid,h,s::text||'/'||h,'received'),
           (s,lineid,h2,s::text||'/'||h2,'received'),
           (s,bad,h3,s::text||'/'||h3,'received');
  cap:=invoice_transport.issue(s,mid);
  if cap is null or length(cap)<>64 then raise exception 'App grant failed'; end if;
  cap:=invoice_transport.issue(s,lineid);
  if cap is null or length(cap)<>64 then raise exception 'LINE grant failed'; end if;
  begin
    perform invoice_transport.issue(s,bad);
    raise exception 'Mismatched APP ID was not blocked';
  exception when check_violation then null; end;
  begin
    insert into public.invoice_image_inbox(store_id,message_id,image_sha256,storage_path,status)
      values(s,lineid||'1',h,s::text||'/'||h,'received');
    raise exception 'Duplicate image was not blocked';
  exception when unique_violation then null; end;
end $$;
rollback;
select 'app grant + LINE grant + invalid id rejection + duplicate rejection passed (rolled back)' as result;

