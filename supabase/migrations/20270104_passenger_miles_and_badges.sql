alter table public.bookings add column if not exists boarded_at timestamptz;

create table if not exists public.passenger_miles_balances (
  user_id uuid primary key references public.users(id) on delete cascade,
  balance bigint not null default 0 check (balance >= 0),
  updated_at timestamptz not null default now()
);

create table if not exists public.passenger_miles_ledger (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.users(id) on delete cascade,
  miles_delta bigint not null check (miles_delta <> 0),
  event_kind text not null check (event_kind in ('flight_award','shop_redemption')),
  source_booking_id uuid references public.bookings(id) on delete set null,
  shop_item_key text,
  details text not null default '',
  created_at timestamptz not null default now(),
  check ((event_kind='flight_award' and miles_delta>0)
      or (event_kind='shop_redemption' and miles_delta<0 and shop_item_key is not null))
);
create unique index if not exists passenger_miles_once_per_booking_idx
  on public.passenger_miles_ledger(source_booking_id) where event_kind='flight_award';
create index if not exists passenger_miles_ledger_user_idx on public.passenger_miles_ledger(user_id,created_at desc);

create table if not exists public.passenger_badges (
  user_id uuid not null references public.users(id) on delete cascade,
  badge_key text not null,
  source text not null check (source in ('flight_milestone','miles_shop')),
  earned_at timestamptz not null default now(),
  primary key (user_id,badge_key)
);

insert into public.system_settings(setting_key,setting_value,description) values
  ('passenger_miles_per_flight','25'::jsonb,'BA Miles awarded per host-confirmed attended flight'),
  ('passenger_miles_badges','[{"key":"first_flight","name":"First Flight","description":"Completed your first attended flight.","flights_required":1,"rarity":"Common"},{"key":"frequent_traveller","name":"Frequent Traveller","description":"Completed 5 attended flights.","flights_required":5,"rarity":"Uncommon"},{"key":"route_explorer","name":"Route Explorer","description":"Completed 10 attended flights.","flights_required":10,"rarity":"Rare"},{"key":"silver_wings","name":"Silver Wings","description":"Completed 25 attended flights.","flights_required":25,"rarity":"Epic"},{"key":"ba_legend","name":"BA Legend","description":"Completed 50 attended flights.","flights_required":50,"rarity":"Legendary"},{"key":"golden_wings","name":"Golden Wings","description":"An exclusive badge redeemed in the BA Miles Shop.","rarity":"Exclusive"}]'::jsonb,'Passenger badge definitions and attended-flight milestones'),
  ('passenger_miles_shop','{"offers":[{"key":"golden_wings_badge","name":"Golden Wings Badge","description":"A permanent Miles Shop exclusive profile badge.","miles_cost":75,"reward_type":"badge","badge_key":"golden_wings"}]}'::jsonb,'Configurable badge-only BA Miles Shop rewards and prices')
on conflict(setting_key) do nothing;

alter table public.passenger_miles_balances enable row level security;
alter table public.passenger_miles_ledger enable row level security;
alter table public.passenger_badges enable row level security;

drop policy if exists "Passenger miles balance self or staff read" on public.passenger_miles_balances;
create policy "Passenger miles balance self or staff read" on public.passenger_miles_balances
  for select using (user_id=auth.uid() or public.current_user_has_tier(3));
drop policy if exists "Passenger miles ledger self or staff read" on public.passenger_miles_ledger;
create policy "Passenger miles ledger self or staff read" on public.passenger_miles_ledger
  for select using (user_id=auth.uid() or public.current_user_has_tier(3));
drop policy if exists "Passenger badges self or staff read" on public.passenger_badges;
create policy "Passenger badges self or staff read" on public.passenger_badges
  for select using (user_id=auth.uid() or public.current_user_has_tier(3));

grant select on public.passenger_miles_balances,public.passenger_miles_ledger,public.passenger_badges to authenticated;
revoke insert,update,delete on public.passenger_miles_balances,public.passenger_miles_ledger,public.passenger_badges from anon,authenticated;

drop trigger if exists audit_passenger_miles_ledger on public.passenger_miles_ledger;
create trigger audit_passenger_miles_ledger after insert or update or delete on public.passenger_miles_ledger
  for each row execute function public.write_audit_row();
drop trigger if exists audit_passenger_badges on public.passenger_badges;
create trigger audit_passenger_badges after insert or update or delete on public.passenger_badges
  for each row execute function public.write_audit_row();

create or replace function public.set_passenger_boarded(target_booking uuid, boarded boolean)
returns jsonb language plpgsql security definer set search_path=public
as $$
declare booked record; new_boarded_at timestamptz;
begin
  if auth.uid() is null or not public.current_user_has_tier(1) then
    raise exception 'Flight Host tier required';
  end if;
  if boarded is null then raise exception 'Boarding confirmation must be true or false'; end if;
  select b.id,b.status,b.boarded_at,f.status as flight_status,f.flight_number
    into booked
  from public.bookings b join public.flights f on f.id=b.flight_id
  where b.id=target_booking for update of b,f;
  if not found then raise exception 'Booking not found'; end if;
  if booked.status not in ('Booked','Flown')
     or booked.flight_status not in ('Boarding','Departing','In Air','Landed') then
    raise exception 'Boarding confirmation is closed for this booking';
  end if;
  new_boarded_at := case when boarded then coalesce(booked.boarded_at,now()) else null end;
  if booked.boarded_at is distinct from new_boarded_at then
    perform set_config('app.reason','Flight Host attendance confirmation for '||booked.flight_number,true);
    update public.bookings set boarded_at=new_boarded_at where id=target_booking;
  end if;
  return jsonb_build_object('boarded',new_boarded_at is not null,'boarded_at',new_boarded_at);
end;
$$;

create or replace function public.award_passenger_miles_on_flight_end()
returns trigger language plpgsql security definer set search_path=public
as $$
declare miles_award bigint; badge_catalog jsonb; awarded_user_id uuid; completed_flights integer; badge_def jsonb;
begin
  if new.status='Ended' and old.status is distinct from new.status and old.status<>'Canceled' then
    select (setting_value #>> '{}')::bigint into miles_award
      from public.system_settings where setting_key='passenger_miles_per_flight';
    select setting_value into badge_catalog
      from public.system_settings where setting_key='passenger_miles_badges';
    if miles_award is null or miles_award<=0 then raise exception 'Passenger miles award is not configured'; end if;
    if jsonb_typeof(badge_catalog)<>'array' then raise exception 'Passenger badge catalog is not configured'; end if;
    perform set_config('app.reason','Verified passenger attendance reward for '||new.flight_number,true);
    for awarded_user_id in
      insert into public.passenger_miles_ledger(user_id,miles_delta,event_kind,source_booking_id,details)
      select b.user_id,miles_award,'flight_award',b.id,new.flight_number
      from public.bookings b
      where b.flight_id=new.id and b.status='Flown' and b.boarded_at is not null
      on conflict (source_booking_id) where event_kind='flight_award' do nothing
      returning user_id
    loop
      insert into public.passenger_miles_balances(user_id,balance)
        values(awarded_user_id,0) on conflict(user_id) do nothing;
      update public.passenger_miles_balances
        set balance=balance+miles_award,updated_at=now()
        where user_id=awarded_user_id;
      select count(*) into completed_flights from public.passenger_miles_ledger
        where user_id=awarded_user_id and event_kind='flight_award';
      for badge_def in
        select value from jsonb_array_elements(badge_catalog) as definitions(value)
        where nullif(value->>'flights_required','') is not null
          and (value->>'flights_required')::integer<=completed_flights
      loop
        insert into public.passenger_badges(user_id,badge_key,source)
          values(awarded_user_id,badge_def->>'key','flight_milestone')
          on conflict(user_id,badge_key) do nothing;
      end loop;
    end loop;
  end if;
  return new;
end;
$$;
drop trigger if exists flights_award_passenger_miles on public.flights;
create trigger flights_award_passenger_miles after update of status on public.flights
  for each row execute function public.award_passenger_miles_on_flight_end();

create or replace function public.purchase_miles_shop_item(item_key text)
returns jsonb language plpgsql security definer set search_path=public
as $$
declare shop_config jsonb; badge_catalog jsonb; offer jsonb; item_cost bigint; reward_type text;
  new_balance bigint; reward_badge text; reward_class text; expiry_days integer;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  select setting_value into shop_config from public.system_settings where setting_key='passenger_miles_shop';
  if jsonb_typeof(shop_config->'offers')<>'array' then raise exception 'BA Miles Shop is not configured'; end if;
  select value into offer from jsonb_array_elements(shop_config->'offers') as offers(value)
    where value->>'key'=item_key;
  if offer is null then raise exception 'Miles Shop item not found'; end if;
  item_cost := (offer->>'miles_cost')::bigint;
  reward_type := offer->>'reward_type';
  if item_cost is null or item_cost<=0 or reward_type is null or reward_type not in ('badge','class_ticket') then
    raise exception 'Miles Shop item is invalid';
  end if;

  insert into public.passenger_miles_balances(user_id,balance)
    values(auth.uid(),0) on conflict(user_id) do nothing;
  select balance into new_balance from public.passenger_miles_balances
    where user_id=auth.uid() for update;
  if new_balance<item_cost then raise exception 'Not enough BA Miles'; end if;

  if reward_type='badge' then
    reward_badge := offer->>'badge_key';
    select setting_value into badge_catalog from public.system_settings where setting_key='passenger_miles_badges';
    if jsonb_typeof(badge_catalog)<>'array' or not exists(
      select 1 from jsonb_array_elements(badge_catalog) as definitions(value)
      where value->>'key'=reward_badge
    ) then raise exception 'Miles Shop badge is not configured'; end if;
    if exists(select 1 from public.passenger_badges where user_id=auth.uid() and badge_key=reward_badge) then
      raise exception 'You already own this badge';
    end if;
  else
    reward_class := offer->>'ticket_class';
    expiry_days := (offer->>'expiry_days')::integer;
    if reward_class is null or reward_class not in ('Economy','Premium Economy','Business','First Class')
       or expiry_days is null or expiry_days not between 1 and 30 then raise exception 'Miles Shop ticket is invalid'; end if;
    if not exists(select 1 from public.class_unlocks where user_id=auth.uid() and class_name=reward_class) then
      raise exception 'Unlock this class before redeeming its Miles Shop ticket';
    end if;
  end if;

  update public.passenger_miles_balances
    set balance=balance-item_cost,updated_at=now()
    where user_id=auth.uid() returning balance into new_balance;
  perform set_config('app.reason','BA Miles Shop redemption: '||item_key,true);
  insert into public.passenger_miles_ledger(user_id,miles_delta,event_kind,shop_item_key,details)
    values(auth.uid(),-item_cost,'shop_redemption',item_key,coalesce(offer->>'name',item_key));
  if reward_type='badge' then
    insert into public.passenger_badges(user_id,badge_key,source)
      values(auth.uid(),reward_badge,'miles_shop');
  else
    insert into public.ticket_inventory(user_id,ticket_kind,ticket_name,purchase_price,expires_at)
      values(auth.uid(),'class',reward_class,0,now()+make_interval(days=>expiry_days));
  end if;
  return jsonb_build_object('balance',new_balance,'reward_type',reward_type,
    'reward_name',coalesce(offer->>'name',item_key));
end;
$$;

revoke all on function public.award_passenger_miles_on_flight_end() from public,anon,authenticated;
revoke execute on function public.set_passenger_boarded(uuid,boolean),public.purchase_miles_shop_item(text)
  from public,anon,authenticated;
grant execute on function public.set_passenger_boarded(uuid,boolean),public.purchase_miles_shop_item(text)
  to authenticated;
