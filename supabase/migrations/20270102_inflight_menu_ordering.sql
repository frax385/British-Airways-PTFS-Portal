begin;

create table if not exists public.flight_menu_orders (
  id uuid primary key default gen_random_uuid(),
  booking_id uuid not null references public.bookings(id) on delete cascade,
  flight_id uuid not null references public.flights(id) on delete cascade,
  user_id uuid not null references public.users(id) on delete cascade,
  order_kind text not null check (order_kind in ('meal','complimentary_snack')),
  order_number integer not null check (order_number>0),
  items jsonb not null check (jsonb_typeof(items)='object'),
  total_price bigint not null check (total_price>=0),
  created_at timestamptz not null default now(),
  unique(booking_id,order_kind,order_number)
);
create index if not exists flight_menu_orders_flight_idx on public.flight_menu_orders(flight_id,created_at);

insert into public.system_settings(setting_key,setting_value,description)
values ('inflight_menu',
  '{"Economy":{"Drinks":{"Cola":2,"Sprite":2,"Coffee":2,"Tea":2,"Water":2},"Food":{"Chicken meal":8,"Beef meal":8,"Fish meal":8,"Vegan meal":8},"Snacks":{"Chocolate bar":3,"Crackers":2}},"Premium Economy":{"Drinks":{"Cola":3,"Sprite":3,"Orange juice":3,"Apple juice":3,"Hot chocolate":3,"Sparkling water":3},"Food":{"Grilled chicken with herb rice":14,"Braised beef with mashed potatoes":14,"Baked fish with vegetables":14,"Vegan pasta with roasted vegetables":14},"Desserts":{"Chocolate brownie":5,"Cheesecake":5},"Snacks":{"Mixed nuts":3,"Crackers":3}},"Business":{"Welcome Drink":{"Orange juice":3,"Champagne":8,"Sparkling water":3,"Coffee or tea":3},"Drinks":{"Lemonade":4,"Orange juice":4,"Apple juice":4,"Sparkling water":5,"White wine":8,"Champagne":10,"Hot chocolate":4},"Food":{"Grilled chicken with creamy pasta":25,"Braised beef with mashed potatoes":25,"Salmon with rice and vegetables":28,"Vegetarian lasagna":22,"Vegan curry with rice":20},"Sides":{"Fresh salad":6,"Bread roll with butter":6},"Desserts":{"Cheesecake":8,"Chocolate cake":8,"Fruit cup":6},"Snacks":{"Mixed nuts":5}},"First Class":{"Welcome Drink":{"Orange juice":0,"Champagne":0,"Sparkling water":0,"Coffee or tea":0},"Drinks":{"Lemonade":0,"Orange juice":0,"Apple juice":0,"Mango juice":0,"Sparkling water":0,"Premium red wine":0,"Premium white wine":0,"Rose wine":0,"Champagne":0},"Appetisers":{"Caesar salad":0,"Tomato basil soup":0,"Shrimp cocktail":0,"Cheese and cracker plate":0},"Food":{"Wagyu beef filet with truffle mashed potatoes":0,"Lobster thermidor with butter sauce":0,"Truffle risotto with parmesan":0,"Lamb rack with rosemary jus":0,"Sushi and sashimi platter":0},"Sides":{"Truffle fries":0,"Buttered asparagus":0,"Saffron rice":0,"Fresh artisan bread basket":0,"Mediterranean couscous salad":0},"Desserts":{"Chocolate lava cake with vanilla ice cream":0,"Mango and passion fruit cheesecake":0,"Fresh tropical fruit platter":0,"Fine cheese board with honey and nuts":0,"Baklava with pistachio":0},"Snacks":{"Chocolate bar":0,"Mixed nuts":0,"Crackers":0}}}'::jsonb,
  'In-flight menu item prices by cabin in GBP')
on conflict (setting_key) do nothing;
update public.system_settings
set setting_value=jsonb_set(setting_value,'{Business,Snacks}',
  '{"Mixed nuts":5,"Crackers":3,"Pretzels":4,"Chocolate bar":4}'::jsonb,true)
where setting_key='inflight_menu'
  and setting_value->'Business'->'Snacks'='{"Mixed nuts":5}'::jsonb;

drop trigger if exists audit_flight_menu_orders on public.flight_menu_orders;
create trigger audit_flight_menu_orders after insert or update or delete on public.flight_menu_orders
for each row execute function public.write_audit_row();

alter table public.flight_menu_orders enable row level security;
drop policy if exists "Flight menu orders self or employee read" on public.flight_menu_orders;
drop policy if exists "Flight menu orders self or assigned crew read" on public.flight_menu_orders;
create policy "Flight menu orders self or assigned crew read" on public.flight_menu_orders for select
  using (user_id=auth.uid() or public.current_user_has_tier(1) or exists(
    select 1 from public.flight_assignments fa where fa.flight_id=flight_menu_orders.flight_id and fa.user_id=auth.uid()
  ));
grant select on public.flight_menu_orders to authenticated;
revoke insert,update,delete on public.flight_menu_orders from anon,authenticated;

create or replace function public.place_flight_menu_order(
  target_booking uuid,selected_items jsonb,order_kind text
)
returns jsonb language plpgsql security definer set search_path=public
as $$
declare booked public.bookings%rowtype; flight_status text; menu jsonb; cabin_menu jsonb;
  category record; choice text; amount_text text; item_count integer; duplicate_count integer;
  meal_count integer; next_order integer; total_price bigint:=0; order_id uuid;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  if order_kind is null or order_kind not in ('meal','complimentary_snack') then raise exception 'Invalid menu order type'; end if;
  if jsonb_typeof(selected_items) is distinct from 'object' or selected_items='{}'::jsonb then
    raise exception 'Choose at least one menu item';
  end if;
  select * into booked from public.bookings where id=target_booking and user_id=auth.uid() for update;
  if not found or booked.status<>'Booked' then raise exception 'An active booking is required'; end if;
  select status into flight_status from public.flights where id=booked.flight_id for update;
  if flight_status is distinct from 'In Air' then raise exception 'Menu ordering is available only while the flight is In Air'; end if;
  select setting_value into menu from public.system_settings where setting_key='inflight_menu';
  cabin_menu:=menu->booked.ticket_class;
  if cabin_menu is null then raise exception 'Menu is not configured for this cabin'; end if;
  select count(*) into meal_count from public.flight_menu_orders
    where booking_id=booked.id and order_kind='meal';
  if order_kind='meal' and booked.ticket_class='Economy' and meal_count>=1 then
    raise exception 'Economy passengers may place one meal order per flight';
  end if;
  if order_kind='meal' and booked.ticket_class='Premium Economy' and meal_count>=2 then
    raise exception 'Premium Economy passengers may place two meal orders per flight';
  end if;
  if order_kind='meal' and booked.ticket_class='Premium Economy' and meal_count=1
    and not exists(select 1 from public.flight_menu_orders where booking_id=booked.id and order_kind='complimentary_snack') then
    raise exception 'Claim the complimentary snack between Premium Economy meal orders';
  end if;
  if order_kind='complimentary_snack' then
    if booked.ticket_class<>'Premium Economy' or meal_count<>1
      or exists(select 1 from public.flight_menu_orders where booking_id=booked.id and order_kind='complimentary_snack') then
      raise exception 'The complimentary snack is available once between Premium Economy meal orders';
    end if;
    if jsonb_object_length(selected_items)<>1 or not (selected_items ? 'Snacks')
      or jsonb_typeof(selected_items->'Snacks')<>'array'
      or jsonb_array_length(selected_items->'Snacks')<>1 then
      raise exception 'Choose exactly one complimentary snack';
    end if;
  end if;
  for category in select key,value from jsonb_each(selected_items) loop
    if not (cabin_menu ? category.key) then raise exception 'Invalid menu category'; end if;
    if jsonb_typeof(category.value)<>'array' then raise exception 'Each menu category must contain a list'; end if;
    item_count:=jsonb_array_length(category.value);
    if item_count>(case when lower(category.key) in ('drinks','snacks') then 2 else 1 end) then
      raise exception 'Choose no more than one item per category, except up to two drinks or snacks';
    end if;
    select count(*)::integer,count(distinct item)::integer into item_count,duplicate_count
      from jsonb_array_elements_text(category.value) as choices(item);
    if item_count<>duplicate_count then raise exception 'You cannot select the same menu item twice'; end if;
    for choice in select jsonb_array_elements_text(category.value) loop
      amount_text:=cabin_menu->category.key->>choice;
      if amount_text is null then raise exception 'Menu item is unavailable for this cabin'; end if;
      if booked.ticket_class='Business' and amount_text::numeric>100 then
        raise exception 'Business menu items cannot exceed £100 each';
      end if;
      total_price:=total_price+amount_text::bigint;
    end loop;
  end loop;
  if order_kind='complimentary_snack' then total_price:=0; next_order:=1;
  else next_order:=meal_count+1; end if;
  if total_price>0 then
    perform set_config('app.reason','In-flight menu purchase for booking '||booked.id,true);
    update public.users set wallet_balance=wallet_balance-total_price
      where id=auth.uid() and wallet_balance>=total_price;
    if not found then raise exception 'Insufficient wallet balance for this order'; end if;
  end if;
  insert into public.flight_menu_orders(booking_id,flight_id,user_id,order_kind,order_number,items,total_price)
    values(booked.id,booked.flight_id,auth.uid(),order_kind,next_order,selected_items,total_price)
    returning id into order_id;
  return jsonb_build_object('id',order_id,'order_kind',order_kind,'order_number',next_order,
    'total_price',total_price,'items',selected_items);
end;
$$;

create or replace function public.get_assigned_flight_manifest()
returns table(flight_id uuid,flight_number text,flight_status text,booking_id uuid,passenger_name text,
  ticket_class text,seat_number text,boarding_code text,priority_boarding boolean,menu_orders jsonb)
language plpgsql stable security definer set search_path=public
as $$
begin
  if auth.uid() is null or not (public.current_user_is_employee() or public.current_user_has_tier(1)) then
    raise exception 'Accepted employee role required';
  end if;
  return query
  select f.id,f.flight_number,f.status,b.id,
    coalesce(nullif(trim(p.roblox_username),''),nullif(trim(p.discord_display_name),''),'Passenger'),
    b.ticket_class,b.seat_number,b.boarding_code,b.priority_boarding,
    coalesce(menu.orders,'[]'::jsonb)
  from public.flights f
  left join public.bookings b on b.flight_id=f.id and b.status='Booked'
  left join public.users p on p.id=b.user_id
  left join lateral (
    select jsonb_agg(jsonb_build_object('order_kind',o.order_kind,'order_number',o.order_number,
      'items',o.items,'total_price',o.total_price,'created_at',o.created_at) order by o.created_at) as orders
    from public.flight_menu_orders o where o.booking_id=b.id
  ) menu on true
  where f.status in ('Scheduled','Boarding','Departing','In Air')
    and (public.current_user_has_tier(1) or exists(
      select 1 from public.flight_assignments fa where fa.flight_id=f.id and fa.user_id=auth.uid()
    ))
  order by f.departure_at,b.seat_number;
end;
$$;

alter function public.set_system_setting(text,jsonb,text) rename to set_system_setting_before_inflight_menu;
revoke execute on function public.set_system_setting_before_inflight_menu(text,jsonb,text) from public,anon,authenticated;
create function public.set_system_setting(setting_name text,setting_value jsonb,reason text)
returns void language plpgsql security definer set search_path=public
as $$
declare config_key text; category_entry record; menu_item record;
begin
  if setting_name<>'inflight_menu' then
    perform public.set_system_setting_before_inflight_menu(setting_name,setting_value,reason);
    return;
  end if;
  if not public.current_user_has_tier(4) then raise exception 'Full Admin tier required'; end if;
  if trim(coalesce(reason,''))='' then raise exception 'A reason is required'; end if;
  if jsonb_typeof(setting_value)<>'object' then raise exception 'In-flight menu settings must be a JSON object'; end if;
  foreach config_key in array array['Economy','Premium Economy','Business','First Class'] loop
    if jsonb_typeof(setting_value->config_key) is distinct from 'object' then
      raise exception 'Every cabin must have a menu';
    end if;
    for category_entry in select key,value from jsonb_each(setting_value->config_key) loop
      if jsonb_typeof(category_entry.value)<>'object' then raise exception 'Each menu category must map item names to prices'; end if;
      for menu_item in select key,value from jsonb_each(category_entry.value) loop
        if jsonb_typeof(menu_item.value)<>'number' or (menu_item.value #>> '{}')::numeric<0
          or (menu_item.value #>> '{}')::numeric<>trunc((menu_item.value #>> '{}')::numeric)
          or (config_key='Business' and (menu_item.value #>> '{}')::numeric>100) then
          raise exception 'Menu prices must be whole pounds; Business menu items may not exceed £100';
        end if;
      end loop;
    end loop;
  end loop;
  perform set_config('app.reason',reason,true);
  update public.system_settings set setting_value=set_system_setting.setting_value,updated_by=auth.uid(),updated_at=now()
    where setting_key=setting_name;
  if not found then raise exception 'Setting not found'; end if;
end;
$$;
revoke execute on function public.set_system_setting(text,jsonb,text) from public,anon,authenticated;
grant execute on function public.set_system_setting(text,jsonb,text) to authenticated;

revoke execute on function public.place_flight_menu_order(uuid,jsonb,text) from public,anon,authenticated;
grant execute on function public.place_flight_menu_order(uuid,jsonb,text) to authenticated;
grant execute on function public.place_flight_menu_order(uuid,jsonb,text) to service_role;
revoke execute on function public.get_assigned_flight_manifest() from public,anon,authenticated;
grant execute on function public.get_assigned_flight_manifest() to authenticated;

commit;
