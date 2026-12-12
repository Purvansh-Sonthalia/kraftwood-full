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
