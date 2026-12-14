-- Shared CRM operations use the caller's existing table and column permissions.
create function public.q_find_crm_customers(p_store_id uuid, p_search text, p_skip integer)
returns table(id uuid, full_name text)
language sql stable security invoker set search_path = ''
as $$
  select c.id, c.full_name
  from public.customers c
  where c.store_id = p_store_id
    and strpos(lower(c.full_name), lower(left(coalesce(p_search, ''), 100))) > 0
  order by c.full_name, c.id limit 101 offset greatest(p_skip, 0)
$$;

create function public.q_customer_visit_stats(p_store_id uuid, p_customer_id uuid)
returns table(visits bigint, priced bigint, total bigint, average numeric, last_visit date, mean_gap numeric)
language sql stable security invoker set search_path = ''
as $$
  select count(*), count(v.amount), sum(v.amount), avg(v.amount), max(v.visit_date),
         (max(v.visit_date) - min(v.visit_date))::numeric / nullif(count(*) - 1, 0)
  from public.customer_visits v
  where v.store_id = p_store_id and v.customer_id = p_customer_id
$$;

create function public.q_crm_save_customer(
  p_store_id uuid, p_customer_id uuid, p_before jsonb, p_changes jsonb
) returns uuid
language plpgsql security invoker set search_path = ''
as $$
declare
  saved uuid;
  allowed text[] := array['full_name', 'company', 'email', 'phone', 'preferences', 'notes'];
begin
  if jsonb_typeof(p_before) is distinct from 'object'
     or jsonb_typeof(p_changes) is distinct from 'object' then
    raise exception 'Invalid customer update' using errcode = '22023';
  end if;
  if p_changes = '{}'::jsonb or p_changes - allowed <> '{}'::jsonb
     or not (p_before ?& array(select jsonb_object_keys(p_changes)))
     or not (p_changes ?& array(select jsonb_object_keys(p_before)))
     or exists(select 1 from jsonb_each(p_changes) f where jsonb_typeof(f.value) not in ('string', 'null')) then
    raise exception 'Invalid customer fields' using errcode = '22023';
  end if;
  update public.customers c set
    full_name   = case when p_changes ? 'full_name' then p_changes->>'full_name' else c.full_name end,
    company     = case when p_changes ? 'company' then p_changes->>'company' else c.company end,
    email       = case when p_changes ? 'email' then p_changes->>'email' else c.email end,
    phone       = case when p_changes ? 'phone' then p_changes->>'phone' else c.phone end,
    preferences = case when p_changes ? 'preferences' then p_changes->>'preferences' else c.preferences end,
    notes       = case when p_changes ? 'notes' then p_changes->>'notes' else c.notes end
  where c.store_id = p_store_id and c.id = p_customer_id and to_jsonb(c) @> p_before
  returning c.id into saved;
  return saved;
end
$$;

revoke all on function public.q_find_crm_customers(uuid,text,integer),
  public.q_customer_visit_stats(uuid,uuid), public.q_crm_save_customer(uuid,uuid,jsonb,jsonb)
  from public, anon, authenticated;
grant execute on function public.q_find_crm_customers(uuid,text,integer),
  public.q_customer_visit_stats(uuid,uuid), public.q_crm_save_customer(uuid,uuid,jsonb,jsonb)
  to authenticated;
