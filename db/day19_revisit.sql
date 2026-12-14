-- Follow-up state belongs to one CRM customer at one store.
create schema q_crm_private;
revoke all on schema q_crm_private from public, anon, authenticated;
grant usage on schema q_crm_private to authenticated;

create table q_crm_private.customer_revisit_status (
  store_id uuid not null,
  customer_id uuid not null,
  consent text not null check (consent in ('granted','declined')),
  consent_on date not null,
  consent_by uuid references auth.users(id) on delete set null,
  snooze_until date,
  handled_on date,
  handled_visit date,
  revision uuid not null default gen_random_uuid(),
  primary key (store_id, customer_id),
  foreign key (customer_id, store_id) references public.customers(id, store_id) on delete cascade,
  check ((handled_on is null) = (handled_visit is null)),
  check (handled_visit <= handled_on),
  check (consent = 'granted' or (snooze_until is null and handled_on is null))
);
create index customer_revisit_consent_by on q_crm_private.customer_revisit_status(consent_by);
alter table q_crm_private.customer_revisit_status enable row level security;
create policy revisit_staff_read on q_crm_private.customer_revisit_status for select to authenticated
  using (store_id in (select s.store_id from public.staff s where s.user_id = (select auth.uid())));
create policy revisit_staff_insert on q_crm_private.customer_revisit_status for insert to authenticated
  with check (consent_by = (select auth.uid()) and store_id in
    (select s.store_id from public.staff s where s.user_id = (select auth.uid())));
create policy revisit_staff_update on q_crm_private.customer_revisit_status for update to authenticated
  using (store_id in (select s.store_id from public.staff s where s.user_id = (select auth.uid())))
  with check (store_id in (select s.store_id from public.staff s where s.user_id = (select auth.uid())));
revoke all on q_crm_private.customer_revisit_status from public, anon, authenticated;
grant select, insert, update (consent, consent_on, consent_by, snooze_until, handled_on, handled_visit, revision)
  on q_crm_private.customer_revisit_status to authenticated;

create view public.q_revisit_overview with (security_invoker = true) as
select c.store_id, c.id as customer_id, c.full_name,
       coalesce(s.consent,'unknown') as consent, s.consent_on, s.revision,
       v.visit_days, v.last_visit, span.cycle_days, due.due_on, s.snooze_until, s.handled_on,
       coalesce(v.last_visit > s.handled_on, false) as returned_after,
       case
         when s.consent is distinct from 'granted' then coalesce(s.consent,'unknown')
         when v.last_visit is null then 'no_visits'
         when s.handled_visit = v.last_visit then 'handled'
         when s.snooze_until > clock.today then 'snoozed'
         when due.due_on <= clock.today then 'due'
         else 'waiting'
       end as state
from public.customers c
cross join lateral (select (statement_timestamp() at time zone 'Asia/Tokyo')::date as today) clock
left join q_crm_private.customer_revisit_status s on (s.store_id,s.customer_id) = (c.store_id,c.id)
cross join lateral (
  select count(distinct h.visit_date) as visit_days, max(h.visit_date) as last_visit, min(h.visit_date) as first_visit
  from public.customer_visits h
  where h.store_id = c.store_id and h.customer_id = c.id and h.visit_date <= clock.today
) v
cross join lateral (
  select case when v.visit_days = 0 then null when v.visit_days = 1 then 30
         else greatest(7,least(90,ceil((v.last_visit - v.first_visit)::numeric / (v.visit_days - 1))::integer)) end as cycle_days
) span
cross join lateral (select v.last_visit + span.cycle_days as due_on) due;

revoke all on public.q_revisit_overview from public, anon, authenticated;
grant select on public.q_revisit_overview to authenticated;

create function public.q_revisit_list(p_store_id uuid, p_view text, p_search text, p_skip integer)
returns setof public.q_revisit_overview
language sql stable security invoker set search_path = ''
as $$
  select o.* from public.q_revisit_overview o
  where o.store_id = p_store_id
    and strpos(lower(o.full_name), lower(left(coalesce(p_search,''),100))) > 0
    and (p_view = 'settings' or (p_view = 'due' and o.state = 'due')
         or (p_view = 'tracking' and o.consent = 'granted' and (o.handled_on is not null or o.state = 'snoozed')))
  order by case when p_view = 'due' then o.due_on end asc nulls last,
           case when p_view = 'tracking' then o.handled_on end desc nulls last,
           o.full_name, o.customer_id
  limit 31 offset greatest(p_skip,0)
$$;

create function public.q_revisit_apply(
  p_store_id uuid, p_customer_id uuid, p_action text, p_revision uuid, p_last_visit date
) returns uuid
language plpgsql security invoker set search_path = ''
as $$
declare
  item public.q_revisit_overview%rowtype;
  new_revision uuid := gen_random_uuid();
  today date := (statement_timestamp() at time zone 'Asia/Tokyo')::date;
begin
  -- Serialize an initial consent record as well as subsequent staff actions.
  perform 1 from public.customers where store_id=p_store_id and id=p_customer_id for no key update;
  if not found then return null; end if;
  select * into item from public.q_revisit_overview where store_id=p_store_id and customer_id=p_customer_id;
  if not found or item.revision is distinct from p_revision then return null; end if;

  if p_action in ('granted','declined') then
    if item.consent = p_action then return item.revision; end if;
    insert into q_crm_private.customer_revisit_status(store_id,customer_id,consent,consent_on,consent_by,revision)
    values (p_store_id,p_customer_id,p_action,today,(select auth.uid()),new_revision)
    on conflict (store_id,customer_id) do update set
      consent=excluded.consent, consent_on=excluded.consent_on, consent_by=excluded.consent_by,
      snooze_until=null, handled_on=null, handled_visit=null, revision=excluded.revision
    where q_crm_private.customer_revisit_status.revision = p_revision;
  elsif p_action in ('handled','snooze') then
    if item.state <> 'due' or item.last_visit is distinct from p_last_visit then return null; end if;
    update q_crm_private.customer_revisit_status set
      snooze_until = case when p_action='snooze' then today + 7 end,
      handled_on = case when p_action='handled' then today else handled_on end,
      handled_visit = case when p_action='handled' then p_last_visit else handled_visit end,
      revision = new_revision
    where store_id=p_store_id and customer_id=p_customer_id and revision=p_revision;
  else
    raise exception 'Invalid follow-up action' using errcode='22023';
  end if;
  if not found then return null; end if;
  return new_revision;
end
$$;
revoke all on function public.q_revisit_list(uuid,text,text,integer),
  public.q_revisit_apply(uuid,uuid,text,uuid,date) from public, anon, authenticated;
grant execute on function public.q_revisit_list(uuid,text,text,integer),
  public.q_revisit_apply(uuid,uuid,text,uuid,date) to authenticated;
