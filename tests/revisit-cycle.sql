-- Run as a project administrator. All rows below are synthetic and rolled back.
begin;
do $$
declare
  u uuid := gen_random_uuid();
  s uuid := gen_random_uuid();
  c uuid := gen_random_uuid();
  today date := (statement_timestamp() at time zone 'Asia/Tokyo')::date;
  rev uuid;
  item public.q_revisit_overview%rowtype;
begin
  insert into auth.users(id) values(u);
  insert into public.stores(id,name) values(s,'再来店サイクル検証');
  insert into public.staff(store_id,user_id) values(s,u);
  perform set_config('request.jwt.claim.sub',u::text,true);
  insert into public.customers(id,store_id,created_by,full_name) values(c,s,u,'架空顧客');
  rev := public.q_revisit_apply(s,c,'granted',null,null);
  insert into public.customer_visits(store_id,customer_id,created_by,visit_date)
    values(s,c,u,today-30),(s,c,u,today-30),(s,c,u,today+4);
  select * into strict item from public.q_revisit_overview where store_id=s and customer_id=c;
  if (item.visit_days,item.cycle_days,item.state) is distinct from (1::bigint,30,'due'::text) then
    raise exception 'Initial threshold, duplicate day or future exclusion failed'; end if;
  if public.q_revisit_apply(s,c,'handled',gen_random_uuid(),today-30) is not null then
    raise exception 'Stale revision accepted'; end if;
  rev := public.q_revisit_apply(s,c,'handled',rev,today-30);
  if rev is null or exists(select 1 from public.q_revisit_list(s,'due','',0)) then
    raise exception 'Handled customer should leave the queue'; end if;
  -- Model a follow-up from yesterday so a new visit today can be observed.
  update q_crm_private.customer_revisit_status set handled_on=today-1 where store_id=s and customer_id=c;
  insert into public.customer_visits(store_id,customer_id,created_by,visit_date) values(s,c,u,today);
  select * into strict item from public.q_revisit_overview where store_id=s and customer_id=c;
  if item.state <> 'waiting' or not item.returned_after or item.due_on <> today+30 then
    raise exception 'Next cycle after return failed'; end if;
end
$$;
rollback;
