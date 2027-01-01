create or replace function public.replace_flight_crew(target_flight uuid, crew_data jsonb, required_aircraft text)
returns void language plpgsql security definer set search_path = public
as $$
declare
  crew_department_key text;
  required_role text;
  crew_member record;
  member_id uuid;
begin
  if jsonb_typeof(crew_data) is distinct from 'object' then raise exception 'Crew assignments must be an object'; end if;
  foreach crew_department_key in array array['pilots','atc','ground_operations','cabin_crew','escorts','coast_guards','airport_workers'] loop
    if jsonb_typeof(crew_data->crew_department_key) is distinct from 'array' then
      raise exception 'Crew assignments for % must be a list', crew_department_key;
    end if;
    if crew_department_key='pilots' and jsonb_array_length(crew_data->crew_department_key)<1 then
      raise exception 'At least one licensed pilot must be assigned';
    end if;
  end loop;

  delete from public.flight_assignments where flight_id=target_flight;
  foreach crew_department_key in array array['pilots','atc','ground_operations','cabin_crew','escorts','coast_guards','airport_workers'] loop
    required_role := case crew_department_key
      when 'pilots' then 'pilot'
      when 'cabin_crew' then 'flight_attendant'
      when 'escorts' then 'escort_pilot'
      when 'coast_guards' then 'coast_guard'
      when 'airport_workers' then 'boarding_agent'
      else crew_department_key
    end;
    for crew_member in
      select value,ordinality from jsonb_array_elements_text(crew_data->crew_department_key) with ordinality
    loop
      begin
        member_id := crew_member.value::uuid;
      exception when invalid_text_representation then
        raise exception 'Invalid employee selected for %', crew_department_key;
      end;
      if not exists (
        select 1 from public.users u
        where u.id=member_id and (
          exists (
            select 1 from public.user_roles ur join public.app_roles ar on ar.id=ur.role_id
            where ur.user_id=u.id and ar.role_key in (required_role,case when crew_department_key='airport_workers' then 'airport_worker' else required_role end)
          ) or exists (
            select 1 from public.ranks r where r.id=u.rank_id
              and r.department_key in (required_role,case when crew_department_key='airport_workers' then 'airport_worker' else required_role end)
          )
        )
      ) then raise exception 'Selected employee is not eligible for %', crew_department_key; end if;
      if crew_department_key='pilots' and not exists (
        select 1 from public.aircraft_licenses l where l.user_id=member_id and l.aircraft=required_aircraft
      ) then raise exception 'Every assigned pilot must hold the required aircraft license'; end if;
      insert into public.flight_assignments(flight_id,user_id,department_key,assignment_order,assigned_by)
      values(target_flight,member_id,crew_department_key,crew_member.ordinality,auth.uid());
    end loop;
  end loop;
  perform public.refresh_flight_crew_roster(target_flight);
end;
$$;
