update public.system_settings s
set setting_value=jsonb_set(
  s.setting_value,
  '{offers}',
  coalesce((
    select jsonb_agg(offer.value order by offer.ordinality)
    from jsonb_array_elements(s.setting_value->'offers') with ordinality as offer(value,ordinality)
    where offer.value->>'reward_type'='badge'
  ),'[]'::jsonb),
  false
),
description='Configurable badge-only BA Miles Shop rewards and prices'
where s.setting_key='passenger_miles_shop'
  and jsonb_typeof(s.setting_value->'offers')='array';

create or replace function public.purchase_miles_shop_item(item_key text)
returns jsonb language plpgsql security definer set search_path=public
as $$
declare shop_config jsonb; badge_catalog jsonb; offer jsonb; item_cost bigint; new_balance bigint; reward_badge text;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  select setting_value into shop_config from public.system_settings where setting_key='passenger_miles_shop';
  if jsonb_typeof(shop_config->'offers') is distinct from 'array' then raise exception 'BA Miles Shop is not configured'; end if;
  select value into offer from jsonb_array_elements(shop_config->'offers') as offers(value)
    where value->>'key'=item_key;
  if offer is null then raise exception 'Miles Shop item not found'; end if;
  item_cost := (offer->>'miles_cost')::bigint;
  if item_cost is null or item_cost<=0 or offer->>'reward_type' is distinct from 'badge' then
    raise exception 'Miles Shop only sells configured badges';
  end if;
  reward_badge := offer->>'badge_key';
  if reward_badge is null then raise exception 'Miles Shop badge is not configured'; end if;
  select setting_value into badge_catalog from public.system_settings where setting_key='passenger_miles_badges';
  if jsonb_typeof(badge_catalog) is distinct from 'array' or not exists(
    select 1 from jsonb_array_elements(badge_catalog) as definitions(value) where value->>'key'=reward_badge
  ) then raise exception 'Miles Shop badge is not configured'; end if;

  insert into public.passenger_miles_balances(user_id,balance)
    values(auth.uid(),0) on conflict(user_id) do nothing;
  select balance into new_balance from public.passenger_miles_balances
    where user_id=auth.uid() for update;
  if new_balance<item_cost then raise exception 'Not enough BA Miles'; end if;
  if exists(select 1 from public.passenger_badges where user_id=auth.uid() and badge_key=reward_badge) then
    raise exception 'You already own this badge';
  end if;

  update public.passenger_miles_balances set balance=balance-item_cost,updated_at=now()
    where user_id=auth.uid() returning balance into new_balance;
  perform set_config('app.reason','BA Miles Shop redemption: '||item_key,true);
  insert into public.passenger_miles_ledger(user_id,miles_delta,event_kind,shop_item_key,details)
    values(auth.uid(),-item_cost,'shop_redemption',item_key,coalesce(offer->>'name',item_key));
  insert into public.passenger_badges(user_id,badge_key,source) values(auth.uid(),reward_badge,'miles_shop');
  return jsonb_build_object('balance',new_balance,'reward_type','badge','reward_name',coalesce(offer->>'name',item_key));
end;
$$;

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
        if jsonb_typeof(config_entry->'flights_required')<>'number' then raise exception 'Badge flight milestones must be whole numbers'; end if;
        required_flights := (config_entry->>'flights_required')::numeric;
        if required_flights<1 or required_flights<>trunc(required_flights) then raise exception 'Badge flight milestones must be positive whole numbers'; end if;
      end if;
    end loop;
    if exists(select 1 from jsonb_array_elements(setting_value) as badges(value) group by value->>'key' having count(*)>1) then
      raise exception 'Badge keys must be unique';
    end if;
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
      if config_entry->>'reward_type' is distinct from 'badge' then raise exception 'BA Miles Shop rewards must be badges'; end if;
      item_key := config_entry->>'badge_key';
      if item_key is null or not exists(
        select 1 from jsonb_array_elements(badge_catalog) as badges(value) where value->>'key'=item_key
      ) then raise exception 'Miles Shop badge % is missing from the badge catalog',item_key; end if;
    end loop;
    if exists(select 1 from jsonb_array_elements(setting_value->'offers') as offers(value) group by value->>'key' having count(*)>1) then
      raise exception 'Miles Shop offer keys must be unique';
    end if;
  else
    raise exception 'Unknown passenger miles setting';
  end if;
  perform set_config('app.reason',reason,true);
  update public.system_settings set setting_value=set_passenger_miles_setting.setting_value,updated_by=auth.uid(),updated_at=now()
    where setting_key=setting_name;
  if not found then raise exception 'Passenger miles setting not found'; end if;
end;
$$;

create or replace function public.current_user_is_portal_owner()
returns boolean language sql stable security definer set search_path=public
as $$
  select auth.uid() is not null and exists(
    select 1 from public.users u where u.id=auth.uid() and u.discord_user_id='962017050174324816'
  );
$$;

create or replace function public.get_owner_preview_members()
returns table(member_id uuid,display_name text,employee_access boolean)
language plpgsql stable security definer set search_path=public
as $$
begin
  if auth.uid() is null or not public.current_user_is_portal_owner() then raise exception 'Portal owner access required'; end if;
  return query
    select u.id,coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member'),
      exists(select 1 from public.user_roles ur join public.app_roles ar on ar.id=ur.role_id
        where ur.user_id=u.id and ar.employee_role)
    from public.users u
    order by coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member');
end;
$$;

create or replace function public.get_owner_member_preview(target_user uuid)
returns jsonb language plpgsql stable security definer set search_path=public
as $$
declare member_view jsonb;
begin
  if auth.uid() is null or not public.current_user_is_portal_owner() then raise exception 'Portal owner access required'; end if;
  with target as (
    select u.*,r.display_name as rank_name,
      coalesce(u.custom_robux_rate,r.hourly_robux_rate,
        (select (setting_value #>> '{}')::numeric from public.system_settings where setting_key='base_robux_rate'),50) as effective_robux_rate,
      exists(select 1 from public.user_roles ur join public.app_roles ar on ar.id=ur.role_id
        where ur.user_id=u.id and ar.employee_role) as employee_access,
      exists(select 1 from public.user_roles ur join public.app_roles ar on ar.id=ur.role_id
        where ur.user_id=u.id and ar.staff_tier>=1) as host_access
    from public.users u left join public.ranks r on r.id=u.rank_id where u.id=target_user
  )
  select jsonb_build_object(
    'profile',jsonb_build_object(
      'roblox_username',u.roblox_username,'discord_display_name',u.discord_display_name,'discord_avatar_url',u.discord_avatar_url,
      'wallet_balance',u.wallet_balance,'rank_name',u.rank_name,'total_flight_minutes',u.total_flight_minutes,
      'robux_owed',u.robux_owed,'total_robux_earned',u.total_robux_earned,'effective_robux_rate',u.effective_robux_rate,
      'employee_access',u.employee_access
    ),
    'roles',coalesce((select jsonb_agg(jsonb_build_object('name',ar.display_name,'employee_role',ar.employee_role,
      'staff_tier',ar.staff_tier) order by ar.staff_tier,ar.display_name)
      from public.user_roles ur join public.app_roles ar on ar.id=ur.role_id where ur.user_id=u.id),'[]'::jsonb),
    'membership',(select jsonb_build_object('tier',vm.membership_tier,'expires_at',vm.expires_at)
      from public.vip_memberships vm where vm.user_id=u.id and vm.expires_at>now() order by vm.expires_at desc limit 1),
    'miles',jsonb_build_object(
      'balance',coalesce((select mb.balance from public.passenger_miles_balances mb where mb.user_id=u.id),0),
      'badges',coalesce((select jsonb_agg(jsonb_build_object('key',pb.badge_key,'source',pb.source,'earned_at',pb.earned_at)
        order by pb.earned_at) from public.passenger_badges pb where pb.user_id=u.id),'[]'::jsonb),
      'badge_catalog',coalesce((select ss.setting_value from public.system_settings ss where ss.setting_key='passenger_miles_badges'),'[]'::jsonb)
    ),
    'inventory',jsonb_build_object(
      'tickets',coalesce((select jsonb_agg(jsonb_build_object('name',ti.ticket_name,'kind',ti.ticket_kind,
        'expires_at',ti.expires_at,'used_at',ti.used_at,'purchase_price',ti.purchase_price)
        order by ti.purchased_at desc) from public.ticket_inventory ti where ti.user_id=u.id),'[]'::jsonb),
      'class_unlocks',coalesce((select jsonb_agg(cu.class_name order by cu.class_name)
        from public.class_unlocks cu where cu.user_id=u.id),'[]'::jsonb)
    ),
    'passes',coalesce((select jsonb_agg(jsonb_build_object('flight_number',f.flight_number,'origin',f.origin,
      'destination',f.destination,'departure_at',f.departure_at,'flight_status',f.status,
      'ticket_class',b.ticket_class,'seat_number',b.seat_number,'boarding_code',b.boarding_code,
      'status',b.status,'priority_boarding',b.priority_boarding) order by b.booked_at desc)
      from public.bookings b join public.flights f on f.id=b.flight_id where b.user_id=u.id),'[]'::jsonb),
    'employee',jsonb_build_object(
      'available',u.employee_access,'rank_name',u.rank_name,'total_flight_minutes',u.total_flight_minutes,
      'robux_owed',u.robux_owed,'total_robux_earned',u.total_robux_earned,'effective_robux_rate',u.effective_robux_rate,
      'licenses',coalesce((select jsonb_agg(al.aircraft order by al.aircraft)
        from public.aircraft_licenses al where al.user_id=u.id),'[]'::jsonb),
      'shifts',coalesce((select jsonb_agg(jsonb_build_object('flight_number',f.flight_number,
        'clocked_in_at',cs.clocked_in_at,'clocked_out_at',cs.clocked_out_at,'minutes_worked',cs.minutes_worked,
        'robux_earned',cs.robux_earned) order by cs.clocked_in_at desc)
        from public.clock_sessions cs left join public.flights f on f.id=cs.flight_id where cs.user_id=u.id),'[]'::jsonb),
      'manifests',coalesce((
        select jsonb_agg(jsonb_build_object('flight_number',f.flight_number,'status',f.status,
          'passengers',coalesce((
            select jsonb_agg(jsonb_build_object('passenger_name',
              coalesce(nullif(trim(p.roblox_username),''),nullif(trim(p.discord_display_name),''),'Passenger'),
              'ticket_class',b.ticket_class,'seat_number',b.seat_number,'boarding_code',b.boarding_code,
              'priority_boarding',b.priority_boarding,'menu_orders',coalesce((
                select jsonb_agg(jsonb_build_object('order_kind',o.order_kind,'order_number',o.order_number,
                  'items',o.items,'total_price',o.total_price) order by o.created_at)
                from public.flight_menu_orders o where o.booking_id=b.id
              ),'[]'::jsonb)
            ) order by b.seat_number)
            from public.bookings b left join public.users p on p.id=b.user_id
            where b.flight_id=f.id and b.status='Booked'
          ),'[]'::jsonb)
        ) order by f.departure_at)
        from public.flights f
        where f.status in ('Scheduled','Boarding','Departing','In Air')
          and (u.host_access or exists(select 1 from public.flight_assignments fa where fa.flight_id=f.id and fa.user_id=u.id))
      ),'[]'::jsonb)
    )
  ) into member_view
  from target u;
  if member_view is null then raise exception 'Member not found'; end if;
  return member_view;
end;
$$;

revoke execute on function public.current_user_is_portal_owner(),
  public.get_owner_preview_members(),public.get_owner_member_preview(uuid)
  from public,anon,authenticated;
grant execute on function public.current_user_is_portal_owner(),
  public.get_owner_preview_members(),public.get_owner_member_preview(uuid) to authenticated;
