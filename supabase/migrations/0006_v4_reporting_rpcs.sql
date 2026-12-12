-- Admin reporting RPCs (owner/admin only).

create or replace function private.assert_admin_report_access(p_org uuid)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if auth.uid() is null then
    raise exception 'not authenticated' using errcode = '28000';
  end if;
  if not private.has_org_role(p_org, array['owner','admin']::public.organization_role[]) then
    raise exception 'access denied' using errcode = '42501';
  end if;
end;
$$;

create or replace function private.report_worksite_filter(p_worksite_ids uuid[])
returns boolean
language sql
immutable
as $$
  select p_worksite_ids is null or array_length(p_worksite_ids, 1) is null;
$$;

create or replace function public.report_daily_attendance(
  p_organization_id uuid,
  p_date_from date,
  p_date_to date,
  p_worksite_ids uuid[] default null,
  p_limit int default 5000
) returns table (
  work_date date,
  worksite_id uuid,
  worksite_name text,
  employee_id uuid,
  employee_name text,
  units numeric,
  marked_by uuid,
  marked_by_username text,
  has_been_corrected boolean,
  total_count bigint
)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_limit int;
begin
  perform private.assert_admin_report_access(p_organization_id);
  if p_date_to < p_date_from then
    raise exception 'invalid date range' using errcode = '22023';
  end if;
  v_limit := greatest(1, least(coalesce(p_limit, 5000), 5000));

  return query
  with base as (
    select
      s.work_date,
      w.id as worksite_id,
      w.name as worksite_name,
      e.id as employee_id,
      e.full_name as employee_name,
      ar.units,
      ar.marked_by,
      up.username::text as marked_by_username,
      (ar.corrected_at is not null) as has_been_corrected
    from public.attendance_sessions s
    join public.worksites w on w.id = s.worksite_id and w.organization_id = s.organization_id
    join public.attendance_records ar on ar.session_id = s.id and ar.organization_id = s.organization_id
    join public.employees e on e.id = ar.employee_id and e.organization_id = ar.organization_id
    left join public.user_profiles up on up.id = ar.marked_by
    where s.organization_id = p_organization_id
      and s.work_date between p_date_from and p_date_to
      and w.is_active
      and (private.report_worksite_filter(p_worksite_ids) or w.id = any(p_worksite_ids))
  ),
  counted as (select count(*)::bigint as cnt from base)
  select
    b.work_date,
    b.worksite_id,
    b.worksite_name,
    b.employee_id,
    b.employee_name,
    b.units,
    b.marked_by,
    b.marked_by_username,
    b.has_been_corrected,
    c.cnt
  from base b
  cross join counted c
  order by b.work_date desc, b.worksite_name, b.employee_name
  limit v_limit;
end;
$$;

create or replace function public.report_monthly_attendance(
  p_organization_id uuid,
  p_date_from date,
  p_date_to date,
  p_worksite_ids uuid[] default null,
  p_group_by text default 'employee',
  p_limit int default 5000
) returns table (
  month text,
  group_id uuid,
  group_label text,
  total_units numeric,
  marked_days bigint,
  total_count bigint
)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_limit int;
  v_group text := lower(coalesce(p_group_by, 'employee'));
begin
  perform private.assert_admin_report_access(p_organization_id);
  if p_date_to < p_date_from then
    raise exception 'invalid date range' using errcode = '22023';
  end if;
  if v_group not in ('employee', 'worksite') then
    raise exception 'invalid group_by' using errcode = '22023';
  end if;
  v_limit := greatest(1, least(coalesce(p_limit, 5000), 5000));

  return query
  with lines as (
    select
      s.work_date,
      e.id as employee_id,
      e.full_name as employee_name,
      w.id as worksite_id,
      w.name as worksite_name,
      ar.units
    from public.attendance_sessions s
    join public.worksites w on w.id = s.worksite_id and w.organization_id = s.organization_id
    join public.attendance_records ar on ar.session_id = s.id
    join public.employees e on e.id = ar.employee_id
    where s.organization_id = p_organization_id
      and s.work_date between p_date_from and p_date_to
      and ar.units > 0
      and ar.proof_image_path is not null
      and length(trim(ar.proof_image_path)) > 0
      and (private.report_worksite_filter(p_worksite_ids) or w.id = any(p_worksite_ids))
  ),
  base as (
    select
      to_char(date_trunc('month', l.work_date), 'YYYY-MM') as month,
      case when v_group = 'worksite' then l.worksite_id else l.employee_id end as group_id,
      case when v_group = 'worksite' then l.worksite_name else l.employee_name end as group_label,
      sum(l.units) as total_units,
      count(distinct l.work_date || ':' || l.employee_id::text)::bigint as marked_days
    from lines l
    group by 1, 2, 3
  ),
  counted as (select count(*)::bigint as cnt from base)
  select b.month, b.group_id, b.group_label, b.total_units, b.marked_days, c.cnt
  from base b
  cross join counted c
  order by b.month desc, b.group_label
  limit v_limit;
end;
$$;

create or replace function public.report_employee_productivity(
  p_organization_id uuid,
  p_date_from date,
  p_date_to date,
  p_worksite_ids uuid[] default null,
  p_limit int default 5000
) returns table (
  employee_id uuid,
  employee_name text,
  total_units numeric,
  marked_days bigint,
  avg_units_per_day numeric,
  total_count bigint
)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_limit int;
begin
  perform private.assert_admin_report_access(p_organization_id);
  if p_date_to < p_date_from then
    raise exception 'invalid date range' using errcode = '22023';
  end if;
  v_limit := greatest(1, least(coalesce(p_limit, 5000), 5000));

  return query
  with lines as (
    select
      e.id as employee_id,
      e.full_name as employee_name,
      s.work_date,
      ar.units
    from public.attendance_sessions s
    join public.worksites w on w.id = s.worksite_id and w.organization_id = s.organization_id
    join public.attendance_records ar on ar.session_id = s.id
    join public.employees e on e.id = ar.employee_id
    where s.organization_id = p_organization_id
      and s.work_date between p_date_from and p_date_to
      and (private.report_worksite_filter(p_worksite_ids) or w.id = any(p_worksite_ids))
  ),
  base as (
    select
      l.employee_id,
      l.employee_name,
      coalesce(sum(l.units), 0) as total_units,
      count(distinct l.work_date)::bigint as marked_days,
      case
        when count(distinct l.work_date) > 0 then
          round(coalesce(sum(l.units), 0) / count(distinct l.work_date), 2)
        else 0
      end as avg_units_per_day
    from lines l
    group by l.employee_id, l.employee_name
  ),
  counted as (select count(*)::bigint as cnt from base)
  select b.employee_id, b.employee_name, b.total_units, b.marked_days, b.avg_units_per_day, c.cnt
  from base b
  cross join counted c
  order by b.total_units desc, b.employee_name
  limit v_limit;
end;
$$;

create or replace function public.report_worksite_productivity(
  p_organization_id uuid,
  p_date_from date,
  p_date_to date,
  p_worksite_ids uuid[] default null,
  p_limit int default 5000
) returns table (
  worksite_id uuid,
  worksite_name text,
  worksite_code text,
  total_units numeric,
  marked_count bigint,
  total_count bigint
)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_limit int;
begin
  perform private.assert_admin_report_access(p_organization_id);
  if p_date_to < p_date_from then
    raise exception 'invalid date range' using errcode = '22023';
  end if;
  v_limit := greatest(1, least(coalesce(p_limit, 5000), 5000));

  return query
  with base as (
    select
      w.id as worksite_id,
      w.name as worksite_name,
      w.code as worksite_code,
      coalesce(sum(ar.units), 0) as total_units,
      count(ar.id) filter (
        where ar.units > 0
          and ar.proof_image_path is not null
          and length(trim(ar.proof_image_path)) > 0
      )::bigint as marked_count
    from public.worksites w
    left join public.attendance_sessions s
      on s.worksite_id = w.id
      and s.organization_id = w.organization_id
      and s.work_date between p_date_from and p_date_to
    left join public.attendance_records ar on ar.session_id = s.id
    where w.organization_id = p_organization_id
      and w.is_active
      and (private.report_worksite_filter(p_worksite_ids) or w.id = any(p_worksite_ids))
    group by w.id, w.name, w.code
  ),
  counted as (select count(*)::bigint as cnt from base)
  select
    b.worksite_id,
    b.worksite_name,
    b.worksite_code,
    b.total_units,
    b.marked_count,
    c.cnt
  from base b
  cross join counted c
  order by b.worksite_name
  limit v_limit;
end;
$$;

create or replace function public.report_supervisor_performance(
  p_organization_id uuid,
  p_date_from date,
  p_date_to date,
  p_worksite_ids uuid[] default null,
  p_limit int default 5000
) returns table (
  supervisor_user_id uuid,
  supervisor_username text,
  sessions_touched bigint,
  records_marked bigint,
  total_units numeric,
  total_count bigint
)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_limit int;
begin
  perform private.assert_admin_report_access(p_organization_id);
  if p_date_to < p_date_from then
    raise exception 'invalid date range' using errcode = '22023';
  end if;
  v_limit := greatest(1, least(coalesce(p_limit, 5000), 5000));

  return query
  with base as (
    select
      ar.marked_by as supervisor_user_id,
      coalesce(up.username::text, ar.marked_by::text) as supervisor_username,
      count(distinct s.id)::bigint as sessions_touched,
      count(ar.id)::bigint as records_marked,
      coalesce(sum(ar.units), 0) as total_units
    from public.attendance_sessions s
    join public.worksites w on w.id = s.worksite_id and w.organization_id = s.organization_id
    join public.attendance_records ar on ar.session_id = s.id
    left join public.user_profiles up on up.id = ar.marked_by
    where s.organization_id = p_organization_id
      and s.work_date between p_date_from and p_date_to
      and (private.report_worksite_filter(p_worksite_ids) or w.id = any(p_worksite_ids))
    group by ar.marked_by, up.username
  ),
  counted as (select count(*)::bigint as cnt from base)
  select
    b.supervisor_user_id,
    b.supervisor_username,
    b.sessions_touched,
    b.records_marked,
    b.total_units,
    c.cnt
  from base b
  cross join counted c
  order by b.total_units desc, b.supervisor_username
  limit v_limit;
end;
$$;

create or replace function public.report_assignment_history(
  p_organization_id uuid,
  p_worksite_ids uuid[] default null,
  p_employee_id uuid default null,
  p_limit int default 5000
) returns table (
  employee_id uuid,
  employee_name text,
  worksite_id uuid,
  worksite_name text,
  effective_from date,
  effective_to date,
  total_count bigint
)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_limit int;
begin
  perform private.assert_admin_report_access(p_organization_id);
  v_limit := greatest(1, least(coalesce(p_limit, 5000), 5000));

  return query
  with base as (
    select
      e.id as employee_id,
      e.full_name as employee_name,
      w.id as worksite_id,
      w.name as worksite_name,
      a.effective_from,
      a.effective_to
    from public.employee_worksite_assignments a
    join public.employees e on e.id = a.employee_id and e.organization_id = a.organization_id
    join public.worksites w on w.id = a.worksite_id and w.organization_id = a.organization_id
    where a.organization_id = p_organization_id
      and (p_employee_id is null or e.id = p_employee_id)
      and (private.report_worksite_filter(p_worksite_ids) or w.id = any(p_worksite_ids))
  ),
  counted as (select count(*)::bigint as cnt from base)
  select
    b.employee_id,
    b.employee_name,
    b.worksite_id,
    b.worksite_name,
    b.effective_from,
    b.effective_to,
    c.cnt
  from base b
  cross join counted c
  order by b.employee_name, b.effective_from desc
  limit v_limit;
end;
$$;

create or replace function public.report_missing_attendance(
  p_organization_id uuid,
  p_date_from date,
  p_date_to date,
  p_worksite_ids uuid[] default null,
  p_limit int default 5000
) returns table (
  work_date date,
  worksite_id uuid,
  worksite_name text,
  worksite_code text,
  total_count bigint
)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_limit int;
begin
  perform private.assert_admin_report_access(p_organization_id);
  if p_date_to < p_date_from then
    raise exception 'invalid date range' using errcode = '22023';
  end if;
  v_limit := greatest(1, least(coalesce(p_limit, 5000), 5000));

  return query
  with site_days as (
    select w.id as worksite_id, w.name as worksite_name, w.code as worksite_code, gs.d::date as work_date
    from public.worksites w
    cross join generate_series(p_date_from, p_date_to, interval '1 day') gs(d)
    where w.organization_id = p_organization_id
      and w.is_active
      and (private.report_worksite_filter(p_worksite_ids) or w.id = any(p_worksite_ids))
  ),
  marked as (
    select distinct s.worksite_id, s.work_date
    from public.attendance_sessions s
    join public.attendance_records ar on ar.session_id = s.id and ar.organization_id = s.organization_id
    where s.organization_id = p_organization_id
      and s.work_date between p_date_from and p_date_to
      and ar.units > 0
      and ar.proof_image_path is not null
      and length(trim(ar.proof_image_path)) > 0
  ),
  base as (
    select sd.work_date, sd.worksite_id, sd.worksite_name, sd.worksite_code
    from site_days sd
    left join marked m on m.worksite_id = sd.worksite_id and m.work_date = sd.work_date
    where m.worksite_id is null
  ),
  counted as (select count(*)::bigint as cnt from base)
  select b.work_date, b.worksite_id, b.worksite_name, b.worksite_code, c.cnt
  from base b
  cross join counted c
  order by b.work_date desc, b.worksite_name
  limit v_limit;
end;
$$;

create or replace function public.report_attendance_corrections(
  p_organization_id uuid,
  p_date_from date,
  p_date_to date,
  p_worksite_ids uuid[] default null,
  p_limit int default 5000
) returns table (
  work_date date,
  employee_id uuid,
  employee_name text,
  worksite_name text,
  actor_username text,
  reason text,
  old_units numeric,
  new_units numeric,
  corrected_at timestamptz,
  total_count bigint
)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_limit int;
begin
  perform private.assert_admin_report_access(p_organization_id);
  if p_date_to < p_date_from then
    raise exception 'invalid date range' using errcode = '22023';
  end if;
  v_limit := greatest(1, least(coalesce(p_limit, 5000), 5000));

  return query
  with base as (
    select
      s.work_date,
      e.id as employee_id,
      e.full_name as employee_name,
      w.name as worksite_name,
      coalesce(up.username::text, ev.actor_id::text) as actor_username,
      ev.reason,
      (ev.old_values ->> 'units')::numeric as old_units,
      (ev.new_values ->> 'units')::numeric as new_units,
      ev.created_at as corrected_at
    from public.attendance_events ev
    join public.attendance_records ar on ar.id = ev.attendance_id and ar.organization_id = ev.organization_id
    join public.attendance_sessions s on s.id = ar.session_id
    join public.worksites w on w.id = s.worksite_id and w.organization_id = s.organization_id
    join public.employees e on e.id = ar.employee_id
    left join public.user_profiles up on up.id = ev.actor_id
    where ev.organization_id = p_organization_id
      and ev.event_type = 'corrected'
      and s.work_date between p_date_from and p_date_to
      and (private.report_worksite_filter(p_worksite_ids) or w.id = any(p_worksite_ids))
  ),
  counted as (select count(*)::bigint as cnt from base)
  select
    b.work_date,
    b.employee_id,
    b.employee_name,
    b.worksite_name,
    b.actor_username,
    b.reason,
    b.old_units,
    b.new_units,
    b.corrected_at,
    c.cnt
  from base b
  cross join counted c
  order by b.corrected_at desc
  limit v_limit;
end;
$$;

create or replace function public.report_unit_distribution(
  p_organization_id uuid,
  p_date_from date,
  p_date_to date,
  p_worksite_ids uuid[] default null,
  p_limit int default 5000
) returns table (
  units numeric,
  record_count bigint,
  total_count bigint
)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_limit int;
begin
  perform private.assert_admin_report_access(p_organization_id);
  if p_date_to < p_date_from then
    raise exception 'invalid date range' using errcode = '22023';
  end if;
  v_limit := greatest(1, least(coalesce(p_limit, 5000), 5000));

  return query
  with base as (
    select ar.units, count(*)::bigint as record_count
    from public.attendance_sessions s
    join public.worksites w on w.id = s.worksite_id and w.organization_id = s.organization_id
    join public.attendance_records ar on ar.session_id = s.id
    where s.organization_id = p_organization_id
      and s.work_date between p_date_from and p_date_to
      and (private.report_worksite_filter(p_worksite_ids) or w.id = any(p_worksite_ids))
    group by ar.units
  ),
  counted as (select count(*)::bigint as cnt from base)
  select b.units, b.record_count, c.cnt
  from base b
  cross join counted c
  order by b.units
  limit v_limit;
end;
$$;

revoke all on function private.assert_admin_report_access(uuid) from public, anon, authenticated;
revoke all on function private.report_worksite_filter(uuid[]) from public, anon, authenticated;

revoke all on function public.report_daily_attendance(uuid, date, date, uuid[], int) from public, anon;
grant execute on function public.report_daily_attendance(uuid, date, date, uuid[], int) to authenticated;

revoke all on function public.report_monthly_attendance(uuid, date, date, uuid[], text, int) from public, anon;
grant execute on function public.report_monthly_attendance(uuid, date, date, uuid[], text, int) to authenticated;

revoke all on function public.report_employee_productivity(uuid, date, date, uuid[], int) from public, anon;
grant execute on function public.report_employee_productivity(uuid, date, date, uuid[], int) to authenticated;

revoke all on function public.report_worksite_productivity(uuid, date, date, uuid[], int) from public, anon;
grant execute on function public.report_worksite_productivity(uuid, date, date, uuid[], int) to authenticated;

revoke all on function public.report_supervisor_performance(uuid, date, date, uuid[], int) from public, anon;
grant execute on function public.report_supervisor_performance(uuid, date, date, uuid[], int) to authenticated;

revoke all on function public.report_assignment_history(uuid, uuid[], uuid, int) from public, anon;
grant execute on function public.report_assignment_history(uuid, uuid[], uuid, int) to authenticated;

revoke all on function public.report_missing_attendance(uuid, date, date, uuid[], int) from public, anon;
grant execute on function public.report_missing_attendance(uuid, date, date, uuid[], int) to authenticated;

revoke all on function public.report_attendance_corrections(uuid, date, date, uuid[], int) from public, anon;
grant execute on function public.report_attendance_corrections(uuid, date, date, uuid[], int) to authenticated;

revoke all on function public.report_unit_distribution(uuid, date, date, uuid[], int) from public, anon;
grant execute on function public.report_unit_distribution(uuid, date, date, uuid[], int) to authenticated;


-- Fix monthly report marked_days when grouping by worksite (count distinct site-days, not employee-days).

create or replace function public.report_monthly_attendance(
  p_organization_id uuid,
  p_date_from date,
  p_date_to date,
  p_worksite_ids uuid[] default null,
  p_group_by text default 'employee',
  p_limit int default 5000
) returns table (
  month text,
  group_id uuid,
  group_label text,
  total_units numeric,
  marked_days bigint,
  total_count bigint
)
language plpgsql stable security definer
set search_path = ''
as $$
declare
  v_limit int;
  v_group text := lower(coalesce(p_group_by, 'employee'));
begin
  perform private.assert_admin_report_access(p_organization_id);
  if p_date_to < p_date_from then
    raise exception 'invalid date range' using errcode = '22023';
  end if;
  if v_group not in ('employee', 'worksite') then
    raise exception 'invalid group_by' using errcode = '22023';
  end if;
  v_limit := greatest(1, least(coalesce(p_limit, 5000), 5000));

  return query
  with lines as (
    select
      s.work_date,
      e.id as employee_id,
      e.full_name as employee_name,
      w.id as worksite_id,
      w.name as worksite_name,
      ar.units
    from public.attendance_sessions s
    join public.worksites w on w.id = s.worksite_id and w.organization_id = s.organization_id
    join public.attendance_records ar on ar.session_id = s.id
    join public.employees e on e.id = ar.employee_id
    where s.organization_id = p_organization_id
      and s.work_date between p_date_from and p_date_to
      and ar.units > 0
      and ar.proof_image_path is not null
      and length(trim(ar.proof_image_path)) > 0
      and (private.report_worksite_filter(p_worksite_ids) or w.id = any(p_worksite_ids))
  ),
  base as (
    select
      to_char(date_trunc('month', l.work_date), 'YYYY-MM') as month,
      case when v_group = 'worksite' then l.worksite_id else l.employee_id end as group_id,
      case when v_group = 'worksite' then l.worksite_name else l.employee_name end as group_label,
      sum(l.units) as total_units,
      count(
        distinct case
          when v_group = 'worksite' then l.work_date::text || ':' || l.worksite_id::text
          else l.work_date::text || ':' || l.employee_id::text
        end
      )::bigint as marked_days
    from lines l
    group by 1, 2, 3
  ),
  counted as (select count(*)::bigint as cnt from base)
  select b.month, b.group_id, b.group_label, b.total_units, b.marked_days, c.cnt
  from base b
  cross join counted c
  order by b.month desc, b.group_label
  limit v_limit;
end;
$$;
