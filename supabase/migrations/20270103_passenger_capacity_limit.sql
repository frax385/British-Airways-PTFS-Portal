begin;

do $$
begin
  if exists (
    select 1 from public.flights f
    where (select count(*) from public.bookings b
      where b.flight_id=f.id and b.status='Booked')>15
  ) then
    raise exception 'Cannot apply the 15-passenger limit: resolve flights with more than 15 booked passengers first';
  end if;
end;
$$;

update public.flights set passenger_capacity=15 where passenger_capacity>15;
alter table public.flights alter column passenger_capacity set default 15;
alter table public.flights drop constraint if exists flights_passenger_capacity_check;
alter table public.flights add constraint flights_passenger_capacity_check
  check (passenger_capacity between 1 and 15);

create or replace function public.create_flight(flight_data jsonb)
returns uuid language plpgsql security definer set search_path = public
as $$
declare new_id uuid; reason text; classes jsonb; crew_data jsonb; departure timestamptz; passenger_limit integer;
begin
  if not public.current_user_has_tier(1) then raise exception 'Flight Host tier required'; end if;
  reason := coalesce(flight_data->>'reason','');
  if trim(reason)='' then raise exception 'A scheduling reason is required'; end if;
  if coalesce(trim(flight_data->>'flight_number'),'')='' or coalesce(trim(flight_data->>'origin'),'')=''
    or coalesce(trim(flight_data->>'destination'),'')='' or coalesce(trim(flight_data->>'aircraft'),'')=''
    or coalesce(trim(flight_data->>'required_license'),'')='' then
    raise exception 'Flight number, route, aircraft, and required license are required';
  end if;
  departure := nullif(flight_data->>'departure_at','')::timestamptz;
  if departure is null then raise exception 'A departure date and time are required'; end if;
  passenger_limit := coalesce((flight_data->>'passenger_capacity')::integer,15);
  if passenger_limit not between 1 and 15 then raise exception 'Passenger capacity must be between 1 and 15'; end if;
  classes := flight_data->'class_availability';
  if jsonb_typeof(classes) is distinct from 'object'
    or not (classes ?& array['Economy','Premium Economy','Business','First Class']) then
    raise exception 'Choose availability for all four cabin classes';
  end if;
  if exists (
    select 1 from jsonb_each(classes) item
    where item.key not in ('Economy','Premium Economy','Business','First Class')
      or jsonb_typeof(item.value)<>'boolean'
  ) then
    raise exception 'Cabin class availability must be true or false';
  end if;
  if not (
    (classes->>'Economy')::boolean or (classes->>'Premium Economy')::boolean
    or (classes->>'Business')::boolean or (classes->>'First Class')::boolean
  ) then
    raise exception 'Select at least one cabin class';
  end if;
  perform set_config('app.reason',reason,true);
  crew_data := flight_data->'crew_assignments';
  if jsonb_typeof(crew_data) is distinct from 'object' then
    raise exception 'Crew assignments must be provided for every department';
  end if;
  insert into public.flights(flight_number,route_code,aircraft_arrival_time,origin,destination,aircraft,required_license,
    departure_at,flight_date,display_time,gate,boarding_begins,boarding_ends,passenger_capacity,host_user_id,class_availability,host_info)
  values(flight_data->>'flight_number',coalesce(flight_data->>'route_code',''),
    coalesce(flight_data->>'aircraft_arrival_time',''),flight_data->>'origin',flight_data->>'destination',
    flight_data->>'aircraft',flight_data->>'required_license',departure,coalesce(flight_data->>'flight_date',''),
    coalesce(flight_data->>'display_time',''),coalesce(flight_data->>'gate',''),
    coalesce(flight_data->>'boarding_begins',''),coalesce(flight_data->>'boarding_ends',''),
    passenger_limit,auth.uid(),classes,coalesce(flight_data->>'host_info',''))
  returning id into new_id;
  perform public.replace_flight_crew(new_id,crew_data,flight_data->>'required_license');
  return new_id;
end;
$$;

commit;
