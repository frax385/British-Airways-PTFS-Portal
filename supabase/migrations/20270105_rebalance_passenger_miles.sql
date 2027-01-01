update public.system_settings
set setting_value='25'::jsonb
where setting_key='passenger_miles_per_flight' and setting_value='10'::jsonb and updated_by is null;

update public.system_settings s
set setting_value=jsonb_set(
  s.setting_value,
  '{offers}',
  (
    select jsonb_agg(
      case
        when offer.value->>'key'='economy_ticket_voucher' and offer.value->>'miles_cost'='100'
          then jsonb_set(offer.value,'{miles_cost}','50'::jsonb,false)
        when offer.value->>'key'='premium_economy_ticket_voucher' and offer.value->>'miles_cost'='250'
          then jsonb_set(offer.value,'{miles_cost}','100'::jsonb,false)
        when offer.value->>'key'='golden_wings_badge' and offer.value->>'miles_cost'='150'
          then jsonb_set(offer.value,'{miles_cost}','75'::jsonb,false)
        else offer.value
      end order by offer.ordinality
    )
    from jsonb_array_elements(s.setting_value->'offers') with ordinality as offer(value,ordinality)
  ),
  false
)
where s.setting_key='passenger_miles_shop'
  and s.updated_by is null
  and jsonb_typeof(s.setting_value->'offers')='array';

create or replace function public.set_passenger_miles_setting(setting_name text, setting_value jsonb, reason text)
returns void language plpgsql security definer set search_path=public
as $$
declare config_entry jsonb; badge_catalog jsonb; required_flights numeric; miles_cost numeric; item_key text;
begin
  if auth.uid() is null or not public.current_user_has_tier(4) then raise exception 'Full Admin tier required'; end if;
  if trim(coalesce(reason,''))='' then raise exception 'A reason is required'; end if;
  if setting_name='passenger_miles_per_flight' then
    if jsonb_typeof(setting_value) is distinct from 'number' then raise exception 'Miles per flight must be a JSON number'; end if;
    miles_cost := (setting_value #>> '{}')::numeric;
    if miles_cost<1 or miles_cost>1000 or miles_cost<>trunc(miles_cost) then
      raise exception 'Miles per flight must be a whole number between 1 and 1,000';
    end if;
  elsif setting_name='passenger_miles_badges' then
    if jsonb_typeof(setting_value) is distinct from 'array' then raise exception 'Badge catalog must be a JSON array'; end if;
    for config_entry in select value from jsonb_array_elements(setting_value) as badges(value) loop
      if jsonb_typeof(config_entry) is distinct from 'object'
         or coalesce(config_entry->>'key','') !~ '^[a-z0-9_]+$'
         or nullif(trim(config_entry->>'name'),'') is null
         or jsonb_typeof(config_entry->'description') is distinct from 'string' then
        raise exception 'Each badge needs a lowercase key, name, and description';
      end if;
      if config_entry ? 'flights_required' and jsonb_typeof(config_entry->'flights_required')<>'null' then
        if jsonb_typeof(config_entry->'flights_required')<>'number' then
          raise exception 'Badge flight milestones must be whole numbers';
        end if;
        required_flights := (config_entry->>'flights_required')::numeric;
        if required_flights<1 or required_flights<>trunc(required_flights) then
          raise exception 'Badge flight milestones must be positive whole numbers';
        end if;
      end if;
    end loop;
    if exists(
      select 1 from jsonb_array_elements(setting_value) as badges(value)
      group by value->>'key' having count(*)>1
    ) then raise exception 'Badge keys must be unique'; end if;
  elsif setting_name='passenger_miles_shop' then
    if jsonb_typeof(setting_value)<>'object' or jsonb_typeof(setting_value->'offers') is distinct from 'array' then
      raise exception 'Miles Shop settings must contain an offers array';
    end if;
    select settings.setting_value into badge_catalog from public.system_settings settings where setting_key='passenger_miles_badges';
    if jsonb_typeof(badge_catalog) is distinct from 'array' then raise exception 'Configure badges before Miles Shop offers'; end if;
    for config_entry in select value from jsonb_array_elements(setting_value->'offers') as offers(value) loop
      if jsonb_typeof(config_entry) is distinct from 'object'
         or coalesce(config_entry->>'key','') !~ '^[a-z0-9_]+$'
         or nullif(trim(config_entry->>'name'),'') is null
         or jsonb_typeof(config_entry->'miles_cost') is distinct from 'number' then
        raise exception 'Each Miles Shop offer needs a lowercase key, name, and numeric miles cost';
      end if;
      miles_cost := (config_entry->>'miles_cost')::numeric;
      if miles_cost<1 or miles_cost>1000000000 or miles_cost<>trunc(miles_cost) then
        raise exception 'Miles Shop prices must be whole numbers from 1 to 1,000,000,000';
      end if;
      if config_entry->>'reward_type'='badge' then
        item_key := config_entry->>'badge_key';
        if not exists(
          select 1 from jsonb_array_elements(badge_catalog) as badges(value) where value->>'key'=item_key
        ) then raise exception 'Miles Shop badge % is missing from the badge catalog',item_key; end if;
      elsif config_entry->>'reward_type'='class_ticket' then
        if config_entry->>'ticket_class' is null or config_entry->>'ticket_class' not in ('Economy','Premium Economy','Business','First Class')
           or jsonb_typeof(config_entry->'expiry_days') is distinct from 'number' then
          raise exception 'Miles Shop ticket offer has an invalid cabin or expiry';
        end if;
        required_flights := (config_entry->>'expiry_days')::numeric;
        if required_flights<1 or required_flights>30 or required_flights<>trunc(required_flights) then
          raise exception 'Miles Shop ticket expiry must be 1 to 30 whole days';
        end if;
      else
        raise exception 'Miles Shop reward type must be badge or class_ticket';
      end if;
    end loop;
    if exists(
      select 1 from jsonb_array_elements(setting_value->'offers') as offers(value)
      group by value->>'key' having count(*)>1
    ) then raise exception 'Miles Shop offer keys must be unique'; end if;
  else
    raise exception 'Unknown passenger miles setting';
  end if;
  perform set_config('app.reason',reason,true);
  update public.system_settings
    set setting_value=set_passenger_miles_setting.setting_value,updated_by=auth.uid(),updated_at=now()
    where setting_key=setting_name;
  if not found then raise exception 'Passenger miles setting not found'; end if;
end;
$$;

revoke execute on function public.set_passenger_miles_setting(text,jsonb,text) from public,anon,authenticated;
grant execute on function public.set_passenger_miles_setting(text,jsonb,text) to authenticated;
