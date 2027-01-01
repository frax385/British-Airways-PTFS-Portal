-- British Airways PTFS portal schema.
-- Apply once to a new Supabase project using the SQL editor.

create extension if not exists pgcrypto;

create table public.ranks (
  id uuid primary key default gen_random_uuid(),
  rank_key text not null unique,
  display_name text not null,
  hourly_robux_rate numeric(10,2) not null default 50 check (hourly_robux_rate >= 0),
  discord_role_id text,
  department_key text not null default '',
  sort_order integer not null default 0,
  created_at timestamptz not null default now()
);

create table public.app_roles (
  id uuid primary key default gen_random_uuid(),
  role_key text not null unique,
  display_name text not null,
  discord_role_id text,
  staff_tier smallint not null default 0 check (staff_tier between 0 and 4),
  employee_role boolean not null default false,
  membership_role boolean not null default false,
  created_at timestamptz not null default now()
);

create table public.users (
  id uuid primary key references auth.users(id) on delete cascade,
  discord_user_id text unique,
  discord_display_name text,
  discord_avatar_url text,
  roblox_username text,
  rank_id uuid references public.ranks(id) on delete set null,
  wallet_balance bigint not null default 0 check (wallet_balance >= 0),
  robux_owed numeric(12,2) not null default 0 check (robux_owed >= 0),
  total_robux_earned numeric(12,2) not null default 0 check (total_robux_earned >= 0),
  custom_robux_rate numeric(10,2) check (custom_robux_rate is null or custom_robux_rate >= 0),
  total_flight_minutes bigint not null default 0 check (total_flight_minutes >= 0),
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.user_roles (
  user_id uuid not null references public.users(id) on delete cascade,
  role_id uuid not null references public.app_roles(id) on delete cascade,
  source text not null default 'website' check (source in ('website','discord','admin')),
  granted_by uuid references public.users(id) on delete set null,
  granted_at timestamptz not null default now(),
  primary key (user_id, role_id)
);

create table public.system_settings (
  setting_key text primary key,
  setting_value jsonb not null,
  description text not null default '',
  updated_by uuid references public.users(id) on delete set null,
  updated_at timestamptz not null default now()
);

create table public.flights (
  id uuid primary key default gen_random_uuid(),
  legacy_flycorex_id text unique,
  flight_number text not null unique,
  route_code text not null default '',
  aircraft_arrival_time text not null default '',
  origin text not null,
  destination text not null,
  aircraft text not null,
  escorts text not null default '',
  pilots text not null default '',
  atc text not null default '',
  ground_ops text not null default '',
  cabin_crew text not null default '',
  coast_guards text not null default '',
  airport_workers text not null default '',
  required_license text not null,
  departure_at timestamptz not null,
  flight_date text not null default '',
  display_time text not null default '',
  gate text not null default '',
  boarding_begins text not null default '',
  boarding_ends text not null default '',
  status text not null default 'Scheduled'
    check (status in ('Scheduled','Boarding','Departing','In Air','Landed','Ended','Canceled')),
  host_user_id uuid references public.users(id) on delete set null,
  pilot_user_id uuid references public.users(id) on delete set null,
  discord_guild_id text,
  discord_channel_id text,
  discord_message_id text,
  discord_event_id text,
  discord_event_notice_sent boolean not null default false,
  passenger_capacity integer not null default 15 check (passenger_capacity between 1 and 15),
  class_availability jsonb not null default '{"Economy":true,"Premium Economy":true,"Business":true,"First Class":true}'::jsonb,
  notes text not null default '',
  host_info text not null default '',
  legacy_payload jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);

create table public.flight_assignments (
  flight_id uuid not null references public.flights(id) on delete cascade,
  user_id uuid not null references public.users(id) on delete cascade,
  department_key text not null check (department_key in (
    'pilots','atc','ground_operations','cabin_crew','escorts','coast_guards','airport_workers'
  )),
  assignment_order integer not null check (assignment_order > 0),
  assigned_by uuid references public.users(id) on delete set null,
  assigned_at timestamptz not null default now(),
  primary key (flight_id,user_id,department_key),
  unique (flight_id,department_key,assignment_order)
);
create index flight_assignments_user_idx on public.flight_assignments(user_id,department_key);

create table public.flight_sync_queue (
  id bigint generated always as identity primary key,
  flight_id uuid not null references public.flights(id) on delete cascade,
  status text not null default 'pending' check (status in ('pending','processing','done','failed')),
  attempts integer not null default 0,
  error_message text,
  created_at timestamptz not null default now(),
  processing_at timestamptz,
  processed_at timestamptz
);
create index flight_sync_pending_idx on public.flight_sync_queue(status, id) where status='pending';

create table public.flight_event_cleanup_queue (
  id bigint generated always as identity primary key,
  discord_event_id text not null unique,
  status text not null default 'pending' check (status in ('pending','processing','done','failed')),
  attempts integer not null default 0,
  error_message text,
  created_at timestamptz not null default now(),
  processing_at timestamptz,
  processed_at timestamptz
);
create index flight_event_cleanup_pending_idx
  on public.flight_event_cleanup_queue(status,id) where status='pending';

create or replace function public.enqueue_deleted_flight_event_cleanup()
returns trigger language plpgsql security definer set search_path=public
as $$
begin
  if old.discord_event_id is not null and old.discord_event_id<>'' then
    insert into public.flight_event_cleanup_queue(discord_event_id)
    values(old.discord_event_id)
    on conflict(discord_event_id) do update
      set status='pending',attempts=0,error_message=null,processing_at=null,processed_at=null;
  end if;
  return old;
end;
$$;
create trigger flights_queue_discord_event_cleanup before delete on public.flights
for each row execute function public.enqueue_deleted_flight_event_cleanup();
revoke all on function public.enqueue_deleted_flight_event_cleanup() from public,anon,authenticated;

create table public.bot_heartbeats (
  bot_key text primary key,
  heartbeat_at timestamptz not null,
  discord_guild_id text not null,
  discord_connected boolean not null default false,
  poll_interval_seconds integer not null check (poll_interval_seconds >= 5),
  aircraft_license_sync_completed boolean not null default false
);

create table public.flycorex_migration_archive (
  source_table text not null check (source_table in ('flights','bookings','audit_log')),
  source_key text not null,
  payload jsonb not null,
  archived_at timestamptz not null default now(),
  primary key (source_table, source_key)
);

create or replace function public.enqueue_flight_sync()
returns trigger language plpgsql set search_path = public
as $$
begin
  if tg_op = 'INSERT' then
    insert into public.flight_sync_queue(flight_id) values(new.id);
  elsif row(new.flight_number,new.route_code,new.aircraft_arrival_time,new.origin,new.destination,new.aircraft,new.escorts,new.pilots,new.atc,
            new.ground_ops,new.cabin_crew,new.coast_guards,new.airport_workers,new.required_license,new.departure_at,
            new.flight_date,new.display_time,new.gate,new.boarding_begins,new.boarding_ends,new.status,new.host_info,
            new.passenger_capacity,new.class_availability)
        is distinct from
        row(old.flight_number,old.route_code,old.aircraft_arrival_time,old.origin,old.destination,old.aircraft,old.escorts,old.pilots,old.atc,
            old.ground_ops,old.cabin_crew,old.coast_guards,old.airport_workers,old.required_license,old.departure_at,
            old.flight_date,old.display_time,old.gate,old.boarding_begins,old.boarding_ends,old.status,old.host_info,
            old.passenger_capacity,old.class_availability) then
    insert into public.flight_sync_queue(flight_id) values(new.id);
  end if;
  return new;
end;
$$;
create trigger flights_queue_discord_sync after insert or update on public.flights
for each row execute function public.enqueue_flight_sync();

create or replace function public.enqueue_booking_flight_sync()
returns trigger language plpgsql set search_path = public
as $$
begin
  if tg_op = 'DELETE' then
    insert into public.flight_sync_queue(flight_id) values(old.flight_id);
    return old;
  end if;
  insert into public.flight_sync_queue(flight_id) values(new.flight_id);
  return new;
end;
$$;

create table public.ticket_inventory (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.users(id) on delete cascade,
  ticket_kind text not null check (ticket_kind in ('class','charter')),
  ticket_name text not null,
  purchase_price bigint check (purchase_price is null or purchase_price >= 0),
  expires_at timestamptz,
  purchased_at timestamptz not null default now(),
  used_at timestamptz,
  expiry_role_sync_queued_at timestamptz,
  booking_id uuid,
  check ((ticket_kind = 'class' and ticket_name in ('Economy','Premium Economy','Business','First Class'))
      or (ticket_kind = 'charter'))
);
create index ticket_inventory_available_idx
  on public.ticket_inventory(user_id, ticket_name, expires_at)
  where used_at is null;

create table public.class_unlocks (
  user_id uuid not null references public.users(id) on delete cascade,
  class_name text not null check (class_name in ('Economy','Premium Economy','Business','First Class','Private Jet Exclusive')),
  unlocked_at timestamptz not null default now(),
  primary key (user_id, class_name)
);
create or replace function public.enqueue_class_unlock_role_sync()
returns trigger language plpgsql security definer set search_path = public
as $$
begin
  insert into public.role_sync_queue(user_id,role_key,action)
  values (case when tg_op='DELETE' then old.user_id else new.user_id end,
          'class:' || case when tg_op='DELETE' then old.class_name else new.class_name end,'sync');
  if tg_op='DELETE' then return old; end if;
  return new;
end;
$$;
create trigger class_unlocks_queue_role_sync after insert or delete on public.class_unlocks
for each row execute function public.enqueue_class_unlock_role_sync();

create table public.bookings (
  id uuid primary key default gen_random_uuid(),
  flight_id uuid not null references public.flights(id) on delete cascade,
  user_id uuid not null references public.users(id) on delete cascade,
  ticket_id uuid references public.ticket_inventory(id) on delete set null,
  ticket_class text not null,
  seat_number text not null,
  boarding_code text not null unique default upper(substr(encode(gen_random_bytes(6),'hex'),1,8)),
  priority_boarding boolean not null default false,
  boarded_at timestamptz,
  status text not null default 'Booked' check (status in ('Booked','Canceled','Refunded','Flown')),
  booked_at timestamptz not null default now(),
  canceled_at timestamptz,
  unique (flight_id, user_id),
  unique (flight_id, seat_number)
);
create trigger bookings_queue_discord_sync after insert or update or delete on public.bookings
for each row execute function public.enqueue_booking_flight_sync();

create table public.passenger_miles_balances (
  user_id uuid primary key references public.users(id) on delete cascade,
  balance bigint not null default 0 check (balance >= 0),
  updated_at timestamptz not null default now()
);

create table public.passenger_miles_ledger (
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
create unique index passenger_miles_once_per_booking_idx
  on public.passenger_miles_ledger(source_booking_id) where event_kind='flight_award';
create index passenger_miles_ledger_user_idx on public.passenger_miles_ledger(user_id,created_at desc);

create table public.passenger_badges (
  user_id uuid not null references public.users(id) on delete cascade,
  badge_key text not null,
  source text not null check (source in ('flight_milestone','miles_shop')),
  earned_at timestamptz not null default now(),
  primary key (user_id,badge_key)
);

create table public.flight_menu_orders (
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
create index flight_menu_orders_flight_idx on public.flight_menu_orders(flight_id,created_at);

create table public.flight_wallet_rewards (
  id uuid primary key default gen_random_uuid(),
  flight_id uuid not null references public.flights(id),
  user_id uuid not null references public.users(id),
  recipient_name text not null,
  amount bigint not null default 5000 check (amount = 5000),
  status text not null default 'pending' check (status in ('pending','approved','void')),
  created_at timestamptz not null default now(),
  approved_by uuid references public.users(id),
  approved_at timestamptz,
  approval_reason text,
  unique (flight_id,user_id),
  check (status <> 'approved' or
    (approved_by is not null and approved_at is not null and nullif(trim(approval_reason),'') is not null))
);
create index flight_wallet_rewards_pending_idx
  on public.flight_wallet_rewards(status,created_at) where status='pending';

create or replace function public.enqueue_inventory_role_sync()
returns trigger language plpgsql security definer set search_path = public
as $$
declare old_key text; new_key text;
begin
  if tg_op <> 'INSERT' then
    old_key := case when old.ticket_kind='class' then 'ticket:' else 'charter:' end || old.ticket_name;
    insert into public.role_sync_queue(user_id,role_key,action) values(old.user_id,old_key,'sync');
  end if;
  if tg_op <> 'DELETE' then
    new_key := case when new.ticket_kind='class' then 'ticket:' else 'charter:' end || new.ticket_name;
    if tg_op='INSERT' then
      insert into public.role_sync_queue(user_id,role_key,action) values(new.user_id,new_key,'sync');
    elsif new.user_id is distinct from old.user_id or new_key is distinct from old_key then
      insert into public.role_sync_queue(user_id,role_key,action) values(new.user_id,new_key,'sync');
    end if;
  end if;
  if tg_op='DELETE' then return old; end if;
  return new;
end;
$$;
create trigger ticket_inventory_queue_role_sync after insert or delete or update of used_at,expires_at,user_id,ticket_kind,ticket_name
on public.ticket_inventory for each row execute function public.enqueue_inventory_role_sync();

create or replace function public.enqueue_flight_booked_role_sync()
returns trigger language plpgsql security definer set search_path = public
as $$
begin
  if tg_op <> 'INSERT' then
    insert into public.role_sync_queue(user_id,role_key,action) values(old.user_id,'flight_booked','sync');
  end if;
  if tg_op='INSERT' then
    insert into public.role_sync_queue(user_id,role_key,action) values(new.user_id,'flight_booked','sync');
  elsif tg_op='UPDATE' and new.user_id is distinct from old.user_id then
    insert into public.role_sync_queue(user_id,role_key,action) values(new.user_id,'flight_booked','sync');
  end if;
  if tg_op='DELETE' then return old; end if;
  return new;
end;
$$;
create trigger bookings_queue_flight_booked_role_sync after insert or delete or update of user_id,status,flight_id
on public.bookings for each row execute function public.enqueue_flight_booked_role_sync();

alter table public.ticket_inventory
  add constraint ticket_inventory_booking_fk foreign key (booking_id) references public.bookings(id) on delete set null;

create table public.clock_sessions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.users(id) on delete cascade,
  flight_id uuid references public.flights(id) on delete set null,
  clocked_in_at timestamptz not null default now(),
  clocked_out_at timestamptz,
  minutes_worked integer,
  effective_robux_rate numeric(10,2),
  robux_earned numeric(12,2),
  adjusted_by uuid references public.users(id) on delete set null,
  adjustment_reason text,
  created_at timestamptz not null default now(),
  check (clocked_out_at is null or clocked_out_at >= clocked_in_at)
);
create unique index one_open_shift_per_user on public.clock_sessions(user_id) where clocked_out_at is null;
create index clock_sessions_open_flight_idx on public.clock_sessions(flight_id) where clocked_out_at is null;

create table public.applications (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.users(id) on delete cascade,
  application_role text not null check (application_role in (
    'Pilot','Air Traffic Control (ATC)','Ground Operations','Flight Attendant',
    'Escort Pilot','Coast Guard','Boarding Agent')),
  answers jsonb not null default '{}'::jsonb,
  status text not null default 'Pending' check (status in ('Pending','Interview','Accepted','Denied')),
  reviewer_id uuid references public.users(id) on delete set null,
  reviewer_notes text,
  submitted_at timestamptz not null default now(),
  reviewed_at timestamptz,
  reapply_after timestamptz
);
create index applications_pending_idx on public.applications(status, submitted_at);

create table public.role_sync_queue (
  id bigint generated always as identity primary key,
  user_id uuid not null references public.users(id) on delete cascade,
  role_key text not null,
  action text not null check (action in ('add','remove','sync')),
  source text not null default 'website' check (source in ('website','discord','admin')),
  status text not null default 'pending' check (status in ('pending','processing','done','failed')),
  attempts integer not null default 0,
  error_message text,
  created_at timestamptz not null default now(),
  processing_at timestamptz,
  processed_at timestamptz
);
create index role_sync_queue_pending_idx on public.role_sync_queue(id) where status = 'pending';

create table public.vip_memberships (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.users(id) on delete cascade,
  membership_tier text not null default 'vip_member_status'
    check (membership_tier in ('frequent_flyer','executive_club','vip_member_status')),
  purchased_at timestamptz not null default now(),
  expires_at timestamptz not null,
  last_claim_at timestamptz,
  total_earned bigint not null default 0 check (total_earned >= 0),
  last_weekly_ticket_at timestamptz,
  expiry_role_sync_queued_at timestamptz
);
create index vip_memberships_user_expiry_idx on public.vip_memberships(user_id, expires_at desc);

create or replace function public.enqueue_vip_role_sync()
returns trigger language plpgsql security definer set search_path = public
as $$
begin
  insert into public.role_sync_queue(user_id,role_key,action)
  values (new.user_id,case new.membership_tier
    when 'executive_club' then 'executive_club' else 'vip' end,'sync');
  return new;
end;
$$;
create trigger vip_memberships_queue_role_sync after insert or update of expires_at,membership_tier
on public.vip_memberships for each row execute function public.enqueue_vip_role_sync();

create table public.payout_receipts (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.users(id) on delete restrict,
  amount numeric(12,2) not null check (amount >= 0),
  paid_by uuid references public.users(id) on delete set null,
  note text not null default '',
  paid_at timestamptz not null default now()
);

create table public.audit_logs (
  id bigint generated always as identity primary key,
  actor_user_id uuid references public.users(id) on delete set null,
  occurred_at timestamptz not null default now(),
  target_type text not null,
  target_id text,
  field_changed text not null,
  old_value jsonb,
  new_value jsonb,
  reason_note text not null default ''
);
create index audit_logs_search_idx on public.audit_logs(occurred_at desc, target_type, target_id);

create table public.private_jet_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.users(id) on delete cascade,
  ticket_id uuid references public.ticket_inventory(id) on delete set null,
  jet_name text not null,
  status text not null default 'Pending' check (status in ('Pending','Claimed','Completed','Canceled')),
  claimed_by uuid references public.users(id) on delete set null,
  requested_at timestamptz not null default now(),
  claimed_at timestamptz
);

create table public.aircraft_licenses (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references public.users(id) on delete cascade,
  aircraft text not null,
  granted_by uuid references public.users(id) on delete set null,
  granted_at timestamptz not null default now(),
  unique (user_id, aircraft)
);

create or replace function public.enqueue_aircraft_license_role_sync()
returns trigger language plpgsql security definer set search_path = public
as $$
begin
  if coalesce(current_setting('app.role_sync_source', true), '') = 'discord_bot' then
    if tg_op = 'DELETE' then return old; end if;
    return new;
  end if;
  if tg_op = 'DELETE' then
    insert into public.role_sync_queue(user_id,role_key,action)
    values(old.user_id,'license:'||old.aircraft,'sync');
    return old;
  end if;
  insert into public.role_sync_queue(user_id,role_key,action)
  values(new.user_id,'license:'||new.aircraft,'sync');
  return new;
end;
$$;
create trigger aircraft_licenses_queue_role_sync after insert or delete on public.aircraft_licenses
for each row execute function public.enqueue_aircraft_license_role_sync();

create table public.bot_economy_cooldowns (
  discord_user_id text not null,
  action text not null check (action in ('work','daily')),
  last_used_at timestamptz not null,
  primary key (discord_user_id, action)
);

create or replace view public.open_shift_review as
select cs.id, cs.user_id, cs.flight_id, cs.clocked_in_at,
  extract(epoch from (now()-cs.clocked_in_at))/3600 >
    coalesce((select (setting_value #>> '{}')::numeric from public.system_settings where setting_key='shift_safety_cap_hours'),3) as over_safety_cap
from public.clock_sessions cs where cs.clocked_out_at is null;

insert into public.ranks (rank_key,display_name,hourly_robux_rate,department_key,sort_order) values
  ('trial_pilot','Trial Pilot',50,'pilot',10),('junior_pilot','Junior Pilot',60,'pilot',20),
  ('pilot','Pilot',75,'pilot',30),('senior_pilot','Senior Pilot',90,'pilot',40),('lead_pilot','Lead Pilot',110,'pilot',50),
  ('trial_air_traffic_control','Trial Air Traffic Control',50,'atc',10),
  ('junior_air_traffic_control','Junior Air Traffic Control',60,'atc',20),
  ('air_traffic_control','Air Traffic Control',75,'atc',30),
  ('senior_air_traffic_control','Senior Air Traffic Control',90,'atc',40),
  ('lead_air_traffic_control','Lead Air Traffic Control',110,'atc',50),
  ('trial_ground_operator','Trial Ground Operator',50,'ground_operations',10),
  ('junior_ground_operator','Junior Ground Operator',60,'ground_operations',20),
  ('ground_operator','Ground Operator',75,'ground_operations',30),
  ('senior_ground_operator','Senior Ground Operator',90,'ground_operations',40),
  ('lead_ground_operator','Lead Ground Operator',110,'ground_operations',50),
  ('trial_flight_attendant','Trial Flight Attendant',50,'flight_attendant',10),
  ('junior_flight_attendant','Junior Flight Attendant',60,'flight_attendant',20),
  ('flight_attendant','Flight Attendant',75,'flight_attendant',30),
  ('senior_flight_attendant','Senior Flight Attendant',90,'flight_attendant',40),
  ('lead_flight_attendant','Lead Flight Attendant',110,'flight_attendant',50),
  ('trial_escort_pilot','Trial Escort Pilot',50,'escort_pilot',10),
  ('junior_escort_pilot','Junior Escort Pilot',60,'escort_pilot',20),
  ('lead_escort_pilot','Lead Escort Pilot',110,'escort_pilot',50)
on conflict (rank_key) do nothing;
insert into public.app_roles (role_key, display_name, staff_tier, employee_role) values
  ('pilot','Pilot',0,true),('atc','Air Traffic Control (ATC)',0,true),
  ('ground_operations','Ground Operations',0,true),('flight_attendant','Flight Attendant',0,true),
  ('escort_pilot','Escort Pilot',0,true),('coast_guard','Coast Guard',0,true),
  ('boarding_agent','Boarding Agent',0,true),('airport_worker','Airport Worker',0,true),
  ('employee','Employee',0,true),
  ('staff','Staff',0,false),('employee_portal_registered','Employee Portal - Registered',0,false),
  ('flight_booked','Flight Booked',0,false),('vip','VIP',0,false),('trusted','Trusted',0,false),
  ('certified','Certified',0,false),('certified_pilot_trainer','Certified Pilot Trainer',0,false),
  ('advertised_content_creator','Advertised Content Creator',0,false),
  ('flight_host','Flight Host',1,false),
  ('hr','HR / Applications',2,false),('employee_manager','Employee Management',3,false),
  ('full_admin','Full Admin',4,false)
on conflict (role_key) do nothing;
insert into public.app_roles (role_key,display_name,staff_tier,employee_role,membership_role) values
  ('executive_club','Executive Club',0,false,true)
on conflict (role_key) do update set membership_role=true;
update public.app_roles set membership_role=true where role_key='vip';
insert into public.system_settings (setting_key, setting_value, description) values
  ('base_robux_rate','50'::jsonb,'Fallback hourly Robux rate'),
  ('rank_rates','{"trial_pilot":50,"junior_pilot":60,"pilot":75,"senior_pilot":90,"lead_pilot":110,"trial_air_traffic_control":50,"junior_air_traffic_control":60,"air_traffic_control":75,"senior_air_traffic_control":90,"lead_air_traffic_control":110,"trial_ground_operator":50,"junior_ground_operator":60,"ground_operator":75,"senior_ground_operator":90,"lead_ground_operator":110,"trial_flight_attendant":50,"junior_flight_attendant":60,"flight_attendant":75,"senior_flight_attendant":90,"lead_flight_attendant":110,"trial_escort_pilot":50,"junior_escort_pilot":60,"lead_escort_pilot":110}'::jsonb,'Department rank hourly Robux rates'),
  ('reapply_cooldown_days','7'::jsonb,'Days after a denied application before reapplying'),
  ('shift_safety_cap_hours','3'::jsonb,'Open-shift threshold for admin review'),
  ('class_unlock_prices','{"Economy":500,"Premium Economy":2500,"Business":7500,"Private Jet Exclusive":10000,"First Class":15000}'::jsonb,'One-time class unlock prices in GBP'),
  ('ticket_prices','{"Economy":250,"Premium Economy":750,"Business":1500,"First Class":4500}'::jsonb,'Seven-day tickets in GBP'),
  ('ticket_expiry_days','7'::jsonb,'Expiry for standard tickets'),
  ('charter_tickets','{"Diamond DA50":5000,"Cessna 402":10000,"Cirrus Vision SF50":15000,"Bombardier Learjet":35000,"Luxury B787":40000,"Luxury A350":50000}'::jsonb,'Private jet charter ticket prices'),
  ('charter_expiry_days','14'::jsonb,'Expiry for charter tickets'),
  ('membership_tiers','{"frequent_flyer":{"price":5000,"duration_days":30,"ticket_discount_percent":15,"charter_discount_percent":0,"class_ticket_expiry_days":10,"charter_ticket_expiry_days":14,"work_daily_bonus_percent":20,"weekly_free_ticket_cooldown_days":7,"reward_amount":0,"reward_interval_hours":0,"reward_cap":0},"executive_club":{"price":25000,"duration_days":30,"ticket_discount_percent":25,"charter_discount_percent":10,"class_ticket_expiry_days":7,"charter_ticket_expiry_days":14,"work_daily_bonus_percent":0,"weekly_free_ticket_cooldown_days":7,"reward_amount":0,"reward_interval_hours":0,"reward_cap":0},"vip_member_status":{"price":100000,"duration_days":30,"ticket_discount_percent":35,"charter_discount_percent":20,"class_ticket_expiry_days":7,"charter_ticket_expiry_days":21,"work_daily_bonus_percent":0,"weekly_free_ticket_cooldown_days":0,"reward_amount":1000,"reward_interval_hours":4,"reward_cap":300000}}'::jsonb,'Prices, duration, discounts, expiry extensions, payout and weekly ticket limits for memberships'),
  ('inflight_menu','{"Economy":{"Drinks":{"Cola":2,"Sprite":2,"Coffee":2,"Tea":2,"Water":2},"Food":{"Chicken meal":8,"Beef meal":8,"Fish meal":8,"Vegan meal":8},"Snacks":{"Chocolate bar":3,"Crackers":2}},"Premium Economy":{"Drinks":{"Cola":3,"Sprite":3,"Orange juice":3,"Apple juice":3,"Hot chocolate":3,"Sparkling water":3},"Food":{"Grilled chicken with herb rice":14,"Braised beef with mashed potatoes":14,"Baked fish with vegetables":14,"Vegan pasta with roasted vegetables":14},"Desserts":{"Chocolate brownie":5,"Cheesecake":5},"Snacks":{"Mixed nuts":3,"Crackers":3}},"Business":{"Welcome Drink":{"Orange juice":3,"Champagne":8,"Sparkling water":3,"Coffee or tea":3},"Drinks":{"Lemonade":4,"Orange juice":4,"Apple juice":4,"Sparkling water":5,"White wine":8,"Champagne":10,"Hot chocolate":4},"Food":{"Grilled chicken with creamy pasta":25,"Braised beef with mashed potatoes":25,"Salmon with rice and vegetables":28,"Vegetarian lasagna":22,"Vegan curry with rice":20},"Sides":{"Fresh salad":6,"Bread roll with butter":6},"Desserts":{"Cheesecake":8,"Chocolate cake":8,"Fruit cup":6},"Snacks":{"Mixed nuts":5}},"First Class":{"Welcome Drink":{"Orange juice":0,"Champagne":0,"Sparkling water":0,"Coffee or tea":0},"Drinks":{"Lemonade":0,"Orange juice":0,"Apple juice":0,"Mango juice":0,"Sparkling water":0,"Premium red wine":0,"Premium white wine":0,"Rose wine":0,"Champagne":0},"Appetisers":{"Caesar salad":0,"Tomato basil soup":0,"Shrimp cocktail":0,"Cheese and cracker plate":0},"Food":{"Wagyu beef filet with truffle mashed potatoes":0,"Lobster thermidor with butter sauce":0,"Truffle risotto with parmesan":0,"Lamb rack with rosemary jus":0,"Sushi and sashimi platter":0},"Sides":{"Truffle fries":0,"Buttered asparagus":0,"Saffron rice":0,"Fresh artisan bread basket":0,"Mediterranean couscous salad":0},"Desserts":{"Chocolate lava cake with vanilla ice cream":0,"Mango and passion fruit cheesecake":0,"Fresh tropical fruit platter":0,"Fine cheese board with honey and nuts":0,"Baklava with pistachio":0},"Snacks":{"Chocolate bar":0,"Mixed nuts":0,"Crackers":0}}}'::jsonb,'In-flight menu item prices by cabin in GBP'),
  ('passenger_miles_per_flight','25'::jsonb,'BA Miles awarded per host-confirmed attended flight'),
  ('passenger_miles_badges','[{"key":"first_flight","name":"First Flight","description":"Completed your first attended flight.","flights_required":1,"rarity":"Common"},{"key":"frequent_traveller","name":"Frequent Traveller","description":"Completed 5 attended flights.","flights_required":5,"rarity":"Uncommon"},{"key":"route_explorer","name":"Route Explorer","description":"Completed 10 attended flights.","flights_required":10,"rarity":"Rare"},{"key":"silver_wings","name":"Silver Wings","description":"Completed 25 attended flights.","flights_required":25,"rarity":"Epic"},{"key":"ba_legend","name":"BA Legend","description":"Completed 50 attended flights.","flights_required":50,"rarity":"Legendary"},{"key":"golden_wings","name":"Golden Wings","description":"An exclusive badge redeemed in the BA Miles Shop.","rarity":"Exclusive"}]'::jsonb,'Passenger badge definitions and attended-flight milestones'),
  ('passenger_miles_shop','{"offers":[{"key":"golden_wings_badge","name":"Golden Wings Badge","description":"A permanent Miles Shop exclusive profile badge.","miles_cost":75,"reward_type":"badge","badge_key":"golden_wings"}]}'::jsonb,'Configurable badge-only BA Miles Shop rewards and prices'),
  ('vip_membership','{"price":100000,"duration_days":30,"reward_amount":1000,"reward_interval_hours":4,"reward_cap":300000}'::jsonb,'Legacy VIP compatibility settings; edit membership_tiers for current behavior'),
  ('discord_role_ids','{}'::jsonb,'Map role keys to Discord role IDs'),
  ('discord_role_names','{"employee":"Employee","flight_host":"Flight Host","full_admin":"FlyCoreX - Admin","pilot":"Pilot","atc":"Air Traffic Control","ground_operations":"Ground Operator","flight_attendant":"Flight Attendant","escort_pilot":"Trial Escort Pilot","coast_guard":"Coast Guard","boarding_agent":"Boarding Agent","airport_worker":"Airport Worker","rank:trial_pilot":"Trial Pilot","rank:junior_pilot":"Junior Pilot","rank:pilot":"Pilot","rank:senior_pilot":"Senior Pilot","rank:lead_pilot":"Lead Pilot","rank:trial_air_traffic_control":"Trial Air Traffic Control","rank:junior_air_traffic_control":"Junior Air Traffic Control","rank:air_traffic_control":"Air Traffic Control","rank:senior_air_traffic_control":"Senior Air Traffic Control","rank:lead_air_traffic_control":"Lead Air Traffic Control","rank:trial_ground_operator":"Trial Ground Operator","rank:junior_ground_operator":"Junior Ground Operator","rank:ground_operator":"Ground Operator","rank:senior_ground_operator":"Senior Ground Operator","rank:lead_ground_operator":"Lead Ground Operator","rank:trial_flight_attendant":"Trial Flight Attendant","rank:junior_flight_attendant":"Junior Flight Attendant","rank:flight_attendant":"Flight Attendant","rank:senior_flight_attendant":"Senior Flight Attendant","rank:lead_flight_attendant":"Lead Flight Attendant","rank:trial_escort_pilot":"Trial Escort Pilot","rank:junior_escort_pilot":"Junior Escort Pilot","rank:lead_escort_pilot":"Lead Escort Pilot"}'::jsonb,'Employee Discord roles only; Flight Host and Full Admin are read only for command permissions'),
  ('discord_channel_ids','{}'::jsonb,'Map channel purposes to Discord channel IDs'),
  ('application_open_Pilot','true'::jsonb,'Pilot application availability'),
  ('application_open_Air Traffic Control (ATC)','true'::jsonb,'ATC application availability'),
  ('application_open_Ground Operations','true'::jsonb,'Ground Operations application availability'),
  ('application_open_Flight Attendant','true'::jsonb,'Flight Attendant application availability'),
  ('application_open_Escort Pilot','true'::jsonb,'Escort Pilot application availability'),
  ('application_open_Coast Guard','true'::jsonb,'Coast Guard application availability'),
  ('application_open_Boarding Agent','true'::jsonb,'Boarding Agent application availability')
on conflict (setting_key) do nothing;
update public.system_settings
set setting_value=jsonb_set(setting_value,'{Business,Snacks}',
  '{"Mixed nuts":5,"Crackers":3,"Pretzels":4,"Chocolate bar":4}'::jsonb,true)
where setting_key='inflight_menu'
  and setting_value->'Business'->'Snacks'='{"Mixed nuts":5}'::jsonb;
update public.system_settings
set setting_value = jsonb_set(setting_value,'{full_admin}',to_jsonb('FlyCoreX - Admin'::text),true)
where setting_key='discord_role_names'
  and setting_value->>'full_admin'='Employee Portal - Admin';
update public.system_settings
set setting_value=setting_value || '{"airport_worker":"Airport Worker"}'::jsonb
where setting_key='discord_role_names';
update public.system_settings
set setting_value='{"hr":"HR / Applications","employee_manager":"Employee Management"}'::jsonb || setting_value
where setting_key='discord_role_names';

create or replace function public.current_user_has_tier(required_tier integer)
returns boolean language sql stable security definer set search_path = public
as $$
  select exists (
    select 1 from public.user_roles ur join public.app_roles ar on ar.id = ur.role_id
    where ur.user_id = auth.uid() and ar.staff_tier >= required_tier
  );
$$;

create or replace function public.current_user_is_employee()
returns boolean language sql stable security definer set search_path = public
as $$
  select exists (
    select 1 from public.user_roles ur join public.app_roles ar on ar.id=ur.role_id
    where ur.user_id=auth.uid() and (ar.employee_role or ar.staff_tier>=1)
  );
$$;

create or replace function public.touch_updated_at()
returns trigger language plpgsql set search_path = public
as $$ begin new.updated_at = now(); return new; end; $$;
create trigger users_touch_updated_at before update on public.users
for each row execute function public.touch_updated_at();
create trigger flights_touch_updated_at before update on public.flights
for each row execute function public.touch_updated_at();

create or replace function public.write_audit_row()
returns trigger language plpgsql security definer set search_path = public
as $$
declare
  before_row jsonb := case when tg_op = 'INSERT' then null else to_jsonb(old) end;
  after_row jsonb := case when tg_op = 'DELETE' then null else to_jsonb(new) end;
  target text;
  k text;
  old_v jsonb;
  new_v jsonb;
  actor uuid;
  reason text;
begin
  target := coalesce(after_row->>'id', before_row->>'id', after_row->>'user_id', before_row->>'user_id',
    after_row->>'flight_id', before_row->>'flight_id');
  actor := auth.uid();
  reason := coalesce(current_setting('app.reason', true), '');
  if actor is not null and tg_table_name in ('user_roles','flights','flight_assignments','applications','system_settings','clock_sessions')
     and public.current_user_has_tier(1) and reason = '' then
    raise exception 'Staff changes require a reason note';
  end if;
  if tg_op = 'INSERT' or tg_op = 'DELETE' then
    insert into public.audit_logs(actor_user_id,target_type,target_id,field_changed,old_value,new_value,reason_note)
    values (actor, tg_table_name, target, tg_op, before_row, after_row, reason);
  else
    for k in select jsonb_object_keys(after_row) loop
      old_v := before_row->k; new_v := after_row->k;
      if old_v is distinct from new_v then
        insert into public.audit_logs(actor_user_id,target_type,target_id,field_changed,old_value,new_value,reason_note)
        values (actor, tg_table_name, target, k, old_v, new_v, reason);
      end if;
    end loop;
  end if;
  if tg_op = 'DELETE' then return old; end if;
  return new;
end;
$$;
create trigger audit_users after insert or update or delete on public.users for each row execute function public.write_audit_row();
create trigger audit_roles after insert or update or delete on public.user_roles for each row execute function public.write_audit_row();
create trigger audit_memberships after insert or update or delete on public.vip_memberships for each row execute function public.write_audit_row();
create trigger audit_flights after insert or update or delete on public.flights for each row execute function public.write_audit_row();
create trigger audit_flight_assignments after insert or update or delete on public.flight_assignments for each row execute function public.write_audit_row();
create trigger audit_flight_wallet_rewards after insert or update or delete on public.flight_wallet_rewards for each row execute function public.write_audit_row();
create trigger audit_applications after insert or update or delete on public.applications for each row execute function public.write_audit_row();
create trigger audit_settings after insert or update or delete on public.system_settings for each row execute function public.write_audit_row();
create trigger audit_shifts after insert or update or delete on public.clock_sessions for each row execute function public.write_audit_row();
create trigger audit_bookings after insert or update or delete on public.bookings for each row execute function public.write_audit_row();
create trigger audit_flight_menu_orders after insert or update or delete on public.flight_menu_orders for each row execute function public.write_audit_row();
create trigger audit_passenger_miles_ledger after insert or update or delete on public.passenger_miles_ledger for each row execute function public.write_audit_row();
create trigger audit_passenger_badges after insert or update or delete on public.passenger_badges for each row execute function public.write_audit_row();
create trigger audit_inventory after insert or update or delete on public.ticket_inventory for each row execute function public.write_audit_row();
create trigger audit_licenses after insert or update or delete on public.aircraft_licenses for each row execute function public.write_audit_row();
create trigger audit_jet_requests after insert or update or delete on public.private_jet_requests for each row execute function public.write_audit_row();
create trigger audit_payouts after insert or update or delete on public.payout_receipts for each row execute function public.write_audit_row();
create trigger audit_unlocks after insert or update or delete on public.class_unlocks for each row execute function public.write_audit_row();
create trigger audit_ranks after insert or update or delete on public.ranks for each row execute function public.write_audit_row();
create trigger audit_app_roles after insert or update or delete on public.app_roles for each row execute function public.write_audit_row();

create or replace function public.queue_flight_wallet_rewards()
returns trigger language plpgsql security definer set search_path = public
as $$
begin
  if new.status = 'Canceled' then
    perform set_config('app.reason','Pending flight rewards voided because the flight was canceled',true);
    update public.flight_wallet_rewards
      set status='void'
      where flight_id=new.id and status='pending';
  elsif new.status = 'Ended' and old.status is distinct from new.status and old.status <> 'Canceled' then
    insert into public.flight_wallet_rewards(flight_id,user_id,recipient_name,amount)
    select new.id, eligible.user_id,
      coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),u.id::text),
      5000
    from (
      select fa.user_id from public.flight_assignments fa where fa.flight_id=new.id
      union
      select b.user_id from public.bookings b where b.flight_id=new.id and b.status='Booked'
    ) eligible
    join public.users u on u.id=eligible.user_id
    on conflict (flight_id,user_id) do nothing;
  end if;
  return new;
end;
$$;
create trigger flights_queue_wallet_rewards after update of status on public.flights
for each row execute function public.queue_flight_wallet_rewards();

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
create trigger flights_award_passenger_miles after update of status on public.flights
for each row execute function public.award_passenger_miles_on_flight_end();

create or replace function public.purchase_miles_shop_item(item_key text)
returns jsonb language plpgsql security definer set search_path=public
as $$
declare shop_config jsonb; badge_catalog jsonb; offer jsonb; item_cost bigint;
  new_balance bigint; reward_badge text;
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

  insert into public.passenger_miles_balances(user_id,balance)
    values(auth.uid(),0) on conflict(user_id) do nothing;
  select balance into new_balance from public.passenger_miles_balances
    where user_id=auth.uid() for update;
  if new_balance<item_cost then raise exception 'Not enough BA Miles'; end if;

  select settings.setting_value into badge_catalog from public.system_settings settings where setting_key='passenger_miles_badges';
  if jsonb_typeof(badge_catalog) is distinct from 'array' or not exists(
    select 1 from jsonb_array_elements(badge_catalog) as definitions(value)
    where value->>'key'=reward_badge
  ) then raise exception 'Miles Shop badge is not configured'; end if;
  if exists(select 1 from public.passenger_badges where user_id=auth.uid() and badge_key=reward_badge) then
    raise exception 'You already own this badge';
  end if;

  update public.passenger_miles_balances
    set balance=balance-item_cost,updated_at=now()
    where user_id=auth.uid() returning balance into new_balance;
  perform set_config('app.reason','BA Miles Shop redemption: '||item_key,true);
  insert into public.passenger_miles_ledger(user_id,miles_delta,event_kind,shop_item_key,details)
    values(auth.uid(),-item_cost,'shop_redemption',item_key,coalesce(offer->>'name',item_key));
  insert into public.passenger_badges(user_id,badge_key,source)
    values(auth.uid(),reward_badge,'miles_shop');
  return jsonb_build_object('balance',new_balance,'reward_type','badge',
    'reward_name',coalesce(offer->>'name',item_key));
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
      if jsonb_typeof(config_entry)<>'object'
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

create or replace function public.current_user_is_portal_owner()
returns boolean language sql stable security definer set search_path=public
as $$
  select auth.uid() is not null and exists(
    select 1 from public.users u
    where u.id=auth.uid() and u.discord_user_id='962017050174324816'
  );
$$;

create or replace function public.get_owner_preview_members()
returns table(member_id uuid,display_name text,employee_access boolean)
language plpgsql stable security definer set search_path=public
as $$
begin
  if auth.uid() is null or not public.current_user_is_portal_owner() then
    raise exception 'Portal owner access required';
  end if;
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
  if auth.uid() is null or not public.current_user_is_portal_owner() then
    raise exception 'Portal owner access required';
  end if;
  with target as (
    select u.*,r.display_name as rank_name,
      coalesce(u.custom_robux_rate,r.hourly_robux_rate,
        (select (setting_value #>> '{}')::numeric from public.system_settings where setting_key='base_robux_rate'),50) as effective_robux_rate,
      exists(select 1 from public.user_roles ur join public.app_roles ar on ar.id=ur.role_id
        where ur.user_id=u.id and ar.employee_role) as employee_access,
      exists(select 1 from public.user_roles ur join public.app_roles ar on ar.id=ur.role_id
        where ur.user_id=u.id and ar.staff_tier>=1) as host_access
    from public.users u left join public.ranks r on r.id=u.rank_id
    where u.id=target_user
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
        from public.clock_sessions cs left join public.flights f on f.id=cs.flight_id
        where cs.user_id=u.id),'[]'::jsonb),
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
          and (u.host_access or exists(select 1 from public.flight_assignments fa
            where fa.flight_id=f.id and fa.user_id=u.id))
      ),'[]'::jsonb)
    )
  ) into member_view
  from target u;
  if member_view is null then raise exception 'Member not found'; end if;
  return member_view;
end;
$$;

create or replace function public.queue_role_sync()
returns trigger language plpgsql security definer set search_path = public
as $$
declare role_name text; employee_role boolean;
begin
  if coalesce(current_setting('app.role_sync_source', true), '') = 'discord_bot' then
    if tg_op = 'DELETE' then return old; end if;
    return new;
  end if;
  if tg_op = 'INSERT' then
    select ar.role_key,ar.employee_role into role_name,employee_role
      from public.app_roles ar where ar.id = new.role_id;
    if not coalesce(employee_role,false) then return new; end if;
    insert into public.role_sync_queue(user_id,role_key,action) values (new.user_id,role_name,'add');
    return new;
  elsif tg_op = 'DELETE' then
    select ar.role_key,ar.employee_role into role_name,employee_role
      from public.app_roles ar where ar.id = old.role_id;
    if not coalesce(employee_role,false) then return old; end if;
    insert into public.role_sync_queue(user_id,role_key,action) values (old.user_id,role_name,'remove');
    return old;
  end if;
  return new;
end;
$$;
create trigger user_roles_queue_sync after insert or delete on public.user_roles
for each row execute function public.queue_role_sync();

create or replace function public.queue_rank_sync()
returns trigger language plpgsql security definer set search_path = public
as $$
declare old_key text; new_key text;
begin
  if coalesce(current_setting('app.role_sync_source', true), '') = 'discord_bot' then
    return new;
  end if;
  if tg_op = 'UPDATE' and old.rank_id is distinct from new.rank_id then
    select rank_key into old_key from public.ranks where id=old.rank_id;
    select rank_key into new_key from public.ranks where id=new.rank_id;
    if old_key is not null and exists (
      select 1 from public.ranks r join public.app_roles ar on ar.role_key=r.department_key
      where r.rank_key=old_key and ar.employee_role
    ) then
      insert into public.role_sync_queue(user_id,role_key,action) values(new.id,'rank:'||old_key,'remove');
    end if;
    if new_key is not null and exists (
      select 1 from public.ranks r join public.app_roles ar on ar.role_key=r.department_key
      where r.rank_key=new_key and ar.employee_role
    ) then
      insert into public.role_sync_queue(user_id,role_key,action) values(new.id,'rank:'||new_key,'add');
    end if;
  end if;
  return new;
end;
$$;
create trigger users_rank_queue_sync after update of rank_id on public.users
for each row execute function public.queue_rank_sync();

create or replace function public.ensure_user_profile()
returns trigger language plpgsql security definer set search_path = public
as $$
begin
  insert into public.users (id, discord_user_id, discord_display_name, discord_avatar_url,wallet_balance)
  values (
    new.id,
    new.raw_user_meta_data->>'provider_id',
    coalesce(new.raw_user_meta_data->>'full_name', new.raw_user_meta_data->>'name'),
    new.raw_user_meta_data->>'avatar_url',
    1000
  ) on conflict (id) do update set
    discord_user_id = coalesce(excluded.discord_user_id, public.users.discord_user_id),
    discord_display_name = coalesce(excluded.discord_display_name, public.users.discord_display_name),
    discord_avatar_url = coalesce(excluded.discord_avatar_url, public.users.discord_avatar_url);
  insert into public.user_roles(user_id,role_id,source)
  select new.id,id,'admin' from public.app_roles where role_key='employee_portal_registered'
  on conflict (user_id,role_id) do nothing;
  return new;
end;
$$;
create trigger auth_user_profile after insert or update of raw_user_meta_data on auth.users
for each row execute function public.ensure_user_profile();

create or replace function public.effective_robux_rate(target_user uuid)
returns numeric language sql stable security definer set search_path = public
as $$
  select coalesce(u.custom_robux_rate,
    (select (setting_value->>r.rank_key)::numeric from public.system_settings where setting_key='rank_rates'),
    r.hourly_robux_rate,
    (select (setting_value #>> '{}')::numeric from public.system_settings where setting_key='base_robux_rate'), 50)
  from public.users u left join public.ranks r on r.id = u.rank_id where u.id = target_user;
$$;

create or replace function public.close_clock_session()
returns trigger language plpgsql security definer set search_path = public
as $$
declare mins integer; rate numeric; earned numeric;
begin
  if old.clocked_out_at is null and new.clocked_out_at is not null then
    mins := greatest(0, floor(extract(epoch from (new.clocked_out_at - new.clocked_in_at))/60)::integer);
    rate := public.effective_robux_rate(new.user_id);
    earned := ceil(mins::numeric * rate / 60);
    new.minutes_worked := mins;
    new.effective_robux_rate := rate;
    new.robux_earned := earned;
    update public.users set
      robux_owed = robux_owed + earned,
      total_robux_earned = total_robux_earned + earned,
      total_flight_minutes = total_flight_minutes + mins
    where id = new.user_id;
  end if;
  return new;
end;
$$;
create trigger clock_session_pay before update of clocked_out_at on public.clock_sessions
for each row execute function public.close_clock_session();

create or replace function public.end_flight_clockouts()
returns trigger language plpgsql security definer set search_path = public
as $$
begin
  if new.status = 'Ended' and old.status <> 'Ended' then
    update public.clock_sessions set clocked_out_at = now()
    where flight_id = new.id and clocked_out_at is null;
  end if;
  if new.status in ('Landed','Ended') and old.status not in ('Landed','Ended') then
    update public.bookings set status='Flown'
    where flight_id=new.id and status='Booked';
  end if;
  return new;
end;
$$;
create trigger flight_end_clockouts after update of status on public.flights
for each row execute function public.end_flight_clockouts();

create or replace function public.submit_application(role_name text, answer_data jsonb)
returns uuid language plpgsql security definer set search_path = public
as $$
declare
  cooldown timestamptz;
  result_id uuid;
  question_count integer;
  long_questions integer[];
  must_be_yes integer[];
  minimum_minutes integer := 0;
  question_number integer;
  answer_key text;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  if role_name not in ('Pilot','Air Traffic Control (ATC)','Ground Operations','Flight Attendant','Escort Pilot','Coast Guard','Boarding Agent') then
    raise exception 'Unsupported application role';
  end if;
  if jsonb_typeof(answer_data) is distinct from 'object' then
    raise exception 'Application answers must be an object';
  end if;
  case role_name
    when 'Pilot' then
      question_count := 7; long_questions := array[1,7]; must_be_yes := array[4]; minimum_minutes := 300;
    when 'Air Traffic Control (ATC)' then
      question_count := 7; long_questions := array[1,7]; must_be_yes := array[5,6];
    when 'Ground Operations' then
      question_count := 6; long_questions := array[1,6]; must_be_yes := array[4];
    when 'Flight Attendant' then
      question_count := 6; long_questions := array[1,6]; must_be_yes := array[4,5];
    when 'Escort Pilot' then
      question_count := 7; long_questions := array[1,7]; must_be_yes := array[4];
    when 'Coast Guard' then
      question_count := 7; long_questions := array[1,7]; must_be_yes := array[4,5,6]; minimum_minutes := 200;
    when 'Boarding Agent' then
      question_count := 6; long_questions := array[1,6]; must_be_yes := array[4,5];
  end case;
  if answer_data->'disclaimer_agreed' is distinct from 'true'::jsonb
    or answer_data->'age_13_plus' is distinct from 'true'::jsonb
    or answer_data->'game_experience_4h' is distinct from 'true'::jsonb
    or answer_data->'can_join_discord_vc' is distinct from 'true'::jsonb
    or answer_data->'no_ai_generated_content' is distinct from 'true'::jsonb then
    raise exception 'All shared requirements must be accepted';
  end if;
  for question_number in 1..question_count loop
    answer_key := 'question_' || question_number;
    if nullif(btrim(answer_data->>answer_key), '') is null then
      raise exception 'Every application question is required';
    end if;
  end loop;
  foreach question_number in array long_questions loop
    answer_key := 'question_' || question_number;
    if length(btrim(answer_data->>answer_key)) < 301 then
      raise exception 'Long-text answers must contain at least 301 non-whitespace characters';
    end if;
  end loop;
  foreach question_number in array must_be_yes loop
    answer_key := 'question_' || question_number;
    if answer_data->>answer_key <> 'Yes' then
      raise exception 'This application requires an eligible answer to every required item';
    end if;
  end loop;
  if answer_data->>'question_2' !~ '^(10|[1-9])$' then
    raise exception 'Activity must be a rating from 1 to 10';
  end if;
  if answer_data->>'question_3' !~ '^[0-9]+$'
    or (answer_data->>'question_3')::numeric < minimum_minutes then
    raise exception 'The in-game minutes requirement is not met';
  end if;
  if exists (select 1 from public.system_settings where setting_key='application_open_' || role_name and setting_value='false'::jsonb) then
    raise exception 'Applications are currently closed for this role';
  end if;
  select max(reapply_after) into cooldown from public.applications
    where user_id=auth.uid() and application_role=role_name and status='Denied';
  if cooldown is not null and cooldown > now() then raise exception 'Reapply cooldown has not elapsed'; end if;
  if exists (select 1 from public.applications where user_id=auth.uid() and application_role=role_name and status in ('Pending','Interview')) then
    raise exception 'An active application already exists';
  end if;
  perform set_config('app.reason','Application submitted by applicant',true);
  insert into public.applications(user_id,application_role,answers)
  values (auth.uid(), role_name, coalesce(answer_data,'{}'::jsonb)) returning id into result_id;
  return result_id;
end;
$$;

create or replace function public.review_application(app_id uuid, decision text, notes text)
returns void language plpgsql security definer set search_path = public
as $$
declare app public.applications%rowtype; role_name text;
begin
  if not public.current_user_has_tier(2) then raise exception 'HR tier required'; end if;
  if decision not in ('Accepted','Denied','Interview') then raise exception 'Invalid decision'; end if;
  if coalesce(trim(notes),'') = '' then raise exception 'A review note is required'; end if;
  select * into app from public.applications where id=app_id for update;
  if not found or app.status not in ('Pending','Interview') then raise exception 'Application is not reviewable'; end if;
  perform set_config('app.reason', notes, true);
  update public.applications set status=decision, reviewer_id=auth.uid(), reviewer_notes=notes, reviewed_at=now(),
    reapply_after=case when decision='Denied' then now() + make_interval(days => coalesce((select (setting_value #>> '{}')::integer from public.system_settings where setting_key='reapply_cooldown_days'),7)) else null end
    where id=app_id;
  if decision='Accepted' then
    role_name := case app.application_role
      when 'Air Traffic Control (ATC)' then 'atc'
      when 'Ground Operations' then 'ground_operations'
      when 'Flight Attendant' then 'flight_attendant'
      when 'Escort Pilot' then 'escort_pilot'
      when 'Coast Guard' then 'coast_guard'
      when 'Boarding Agent' then 'boarding_agent'
      else lower(replace(app.application_role,' ','_')) end;
    insert into public.user_roles(user_id,role_id,granted_by)
    select app.user_id,id,auth.uid() from public.app_roles
    where role_key in (role_name,'employee','staff')
    on conflict do nothing;
  end if;
end;
$$;

create or replace function public.book_flight(target_flight uuid, requested_class text)
returns public.bookings language plpgsql security definer set search_path = public
as $$
declare f public.flights%rowtype; t public.ticket_inventory%rowtype; result public.bookings%rowtype; assigned_seat text;
  has_priority boolean;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  select * into f from public.flights where id=target_flight for update;
  if not found or f.status not in ('Scheduled','Boarding') then raise exception 'Flight is not bookable'; end if;
  if coalesce((f.class_availability->>requested_class)::boolean,false) is not true then raise exception 'Class is unavailable'; end if;
  if not exists(select 1 from public.class_unlocks where user_id=auth.uid() and class_name=requested_class) then
    raise exception 'Unlock this class before booking';
  end if;
  if (select count(*) from public.bookings where flight_id=f.id and status='Booked') >= f.passenger_capacity then raise exception 'Flight is full'; end if;
  if exists(select 1 from public.bookings where flight_id=f.id and user_id=auth.uid() and status='Booked') then raise exception 'Already booked'; end if;
  select ((seats.seat_index-1)/6+1)::text || substr('ABCDEF',((seats.seat_index-1)%6)+1,1)
  into assigned_seat
  from generate_series(1,f.passenger_capacity) as seats(seat_index)
  where not exists(
    select 1 from public.bookings b
    where b.flight_id=f.id
     and b.seat_number=((seats.seat_index-1)/6+1)::text || substr('ABCDEF',((seats.seat_index-1)%6)+1,1)
  )
  order by seats.seat_index
  limit 1;
  if assigned_seat is null then raise exception 'No seats remain on this flight'; end if;
  select exists(
    select 1 from public.vip_memberships where user_id=auth.uid()
      and membership_tier='executive_club' and expires_at>now()
  ) into has_priority;
  select * into t from public.ticket_inventory
    where user_id=auth.uid() and ticket_kind='class' and ticket_name=requested_class and used_at is null and (expires_at is null or expires_at > now())
    order by expires_at nulls first, purchased_at for update limit 1;
  if not found then raise exception 'No valid ticket for this class'; end if;
  insert into public.bookings(flight_id,user_id,ticket_id,ticket_class,seat_number,priority_boarding)
    values(f.id,auth.uid(),t.id,requested_class,assigned_seat,has_priority) returning * into result;
  update public.ticket_inventory set used_at=now(),booking_id=result.id where id=t.id;
  return result;
end;
$$;

create or replace function public.cancel_flight(target_flight uuid, reason text)
returns void language plpgsql security definer set search_path = public
as $$
begin
  if not public.current_user_has_tier(1) then raise exception 'Flight Host tier required'; end if;
  if coalesce(trim(reason),'')='' then raise exception 'A cancellation reason is required'; end if;
  perform set_config('app.reason',reason,true);
  update public.flights set status='Canceled',notes=concat_ws(E'\n',notes,'Cancellation: '||reason)
    where id=target_flight and status<>'Canceled';
  if not found then raise exception 'Flight not found or already canceled'; end if;
  update public.bookings set status='Refunded',canceled_at=now()
    where flight_id=target_flight and status='Booked';
  update public.ticket_inventory ti set used_at=null,booking_id=null
    from public.bookings b where b.flight_id=target_flight and b.status='Refunded' and b.ticket_id=ti.id;
  update public.ticket_inventory ti set expires_at=now()+make_interval(days=>coalesce((
    select (setting_value #>> '{}')::integer from public.system_settings where setting_key='ticket_expiry_days'
  ),7))
  from public.bookings b where b.flight_id=target_flight and b.status='Refunded' and b.ticket_id=ti.id;
end;
$$;

create or replace function public.cancel_booking(target_booking uuid)
returns bigint language plpgsql security definer set search_path = public
as $$
declare booked public.bookings%rowtype; flight_status text; purchase_price bigint; refund bigint; base_price bigint;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  select * into booked from public.bookings
    where id=target_booking and user_id=auth.uid() for update;
  if not found or booked.status<>'Booked' then raise exception 'Active booking not found'; end if;
  select status into flight_status from public.flights where id=booked.flight_id for update;
  if flight_status not in ('Scheduled','Boarding') then
    raise exception 'Bookings can only be canceled before departure';
  end if;
  if booked.ticket_id is not null then
    select ti.purchase_price into purchase_price from public.ticket_inventory ti where ti.id=booked.ticket_id;
  end if;
  if purchase_price is null then
    select (setting_value->>booked.ticket_class)::bigint into base_price
      from public.system_settings where setting_key='ticket_prices';
    purchase_price := coalesce(base_price,0);
  end if;
  refund := round(purchase_price*0.25)::bigint;
  perform set_config('app.reason','Passenger canceled booking; 25% ticket-price refund',true);
  update public.bookings set status='Canceled',canceled_at=now() where id=booked.id;
  update public.users set wallet_balance=wallet_balance+refund where id=auth.uid();
  return refund;
end;
$$;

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

create or replace function public.refund_unused_ticket(target_ticket uuid)
returns bigint language plpgsql security definer set search_path = public
as $$
declare ticket public.ticket_inventory%rowtype; base_price bigint; refund bigint; price_setting text;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  select * into ticket from public.ticket_inventory
    where id=target_ticket and user_id=auth.uid() and used_at is null for update;
  if not found then raise exception 'Unused ticket not found'; end if;
  base_price := ticket.purchase_price;
  if base_price is null then
    price_setting := case when ticket.ticket_kind='class' then 'ticket_prices' else 'charter_tickets' end;
    select (setting_value->>ticket.ticket_name)::bigint into base_price
      from public.system_settings where setting_key=price_setting;
  end if;
  refund := round(coalesce(base_price,0)*0.25)::bigint;
  perform set_config('app.reason','Unused ticket returned; 25% purchase-price refund',true);
  delete from public.ticket_inventory where id=ticket.id;
  update public.users set wallet_balance=wallet_balance+refund where id=auth.uid();
  return refund;
end;
$$;

create or replace function public.purchase_store_item_for_user(target_user uuid,item_name text,item_kind text)
returns bigint language plpgsql security definer set search_path = public
as $$
declare price bigint; expiry_days integer; settings_key text; amount_text text; tiers jsonb;
  active_tier text; tier_config jsonb; discount numeric := 0; active_membership public.vip_memberships%rowtype;
begin
  perform 1 from public.users where id=target_user for update;
  if not found then raise exception 'User not found'; end if;
  select setting_value into tiers from public.system_settings where setting_key='membership_tiers';
  if item_kind in ('membership','vip') then
    item_name := case item_name
      when 'VIP Member Status' then 'vip_member_status'
      when 'VIP' then 'vip_member_status'
      else item_name end;
    if item_name not in ('frequent_flyer','executive_club','vip_member_status') then
      raise exception 'Unknown membership tier';
    end if;
    select * into active_membership from public.vip_memberships
      where user_id=target_user and expires_at>now() order by expires_at desc limit 1 for update;
    if found then
      if array_position(array['frequent_flyer','executive_club','vip_member_status'],item_name)
        <= array_position(array['frequent_flyer','executive_club','vip_member_status'],active_membership.membership_tier) then
        raise exception 'Only a higher membership tier can replace your active membership';
      end if;
      perform set_config('app.reason','Membership upgraded to '||item_name,true);
      update public.vip_memberships set expires_at=now() where id=active_membership.id;
    end if;
    tier_config := tiers->item_name;
    if tier_config is null then raise exception 'Membership tier is not configured'; end if;
    price := (tier_config->>'price')::bigint;
    update public.users set wallet_balance=wallet_balance-price where id=target_user and wallet_balance>=price;
    if not found then raise exception 'Insufficient balance'; end if;
    perform set_config('app.reason','Purchased membership: '||item_name,true);
    insert into public.vip_memberships(user_id,membership_tier,expires_at)
      values(target_user,item_name,now()+make_interval(days=>(tier_config->>'duration_days')::integer));
    return price;
  elsif item_kind='unlock' then
    select (setting_value->>item_name)::bigint into price from public.system_settings where setting_key='class_unlock_prices';
    if price is null then raise exception 'Unknown unlock'; end if;
    if exists(select 1 from public.class_unlocks where user_id=target_user and class_name=item_name) then raise exception 'Already unlocked'; end if;
    update public.users set wallet_balance=wallet_balance-price where id=target_user and wallet_balance>=price;
    if not found then raise exception 'Insufficient balance'; end if;
    insert into public.class_unlocks(user_id,class_name) values(target_user,item_name);
  elsif item_kind in ('ticket','charter') then
    if item_kind='ticket' and not exists(select 1 from public.class_unlocks where user_id=target_user and class_name=item_name) then
      raise exception 'Unlock this class before buying tickets';
    end if;
    if item_kind='charter' and not exists(select 1 from public.class_unlocks where user_id=target_user and class_name='Private Jet Exclusive') then
      raise exception 'Unlock Private Jet Exclusive before buying a charter ticket';
    end if;
    select membership_tier into active_tier from public.vip_memberships
      where user_id=target_user and expires_at>now() order by expires_at desc limit 1;
    tier_config := tiers->active_tier;
    settings_key := case when item_kind='ticket' then 'ticket_prices' else 'charter_tickets' end;
    select setting_value->>item_name into amount_text from public.system_settings where setting_key=settings_key;
    if amount_text is null or amount_text='null' then raise exception 'Unknown or unavailable ticket'; end if;
    price := amount_text::bigint;
    if active_tier is not null then
      discount := case when item_kind='ticket' then
        coalesce((tier_config->>'ticket_discount_percent')::numeric,0)
        else coalesce((tier_config->>'charter_discount_percent')::numeric,0) end;
      price := round(price*(100-discount)/100)::bigint;
    end if;
    update public.users set wallet_balance=wallet_balance-price where id=target_user and wallet_balance>=price;
    if not found then raise exception 'Insufficient balance'; end if;
    select (setting_value #>> '{}')::integer into expiry_days from public.system_settings
      where setting_key=case when item_kind='ticket' then 'ticket_expiry_days' else 'charter_expiry_days' end;
    if active_tier is not null then
      expiry_days := (tier_config->>case when item_kind='ticket' then 'class_ticket_expiry_days' else 'charter_ticket_expiry_days' end)::integer;
    end if;
    perform set_config('app.reason','Purchased '||item_kind||' ticket: '||item_name,true);
    insert into public.ticket_inventory(user_id,ticket_kind,ticket_name,purchase_price,expires_at)
      values(target_user,case when item_kind='ticket' then 'class' else 'charter' end,item_name,price,
        now()+make_interval(days=>coalesce(expiry_days,case when item_kind='ticket' then 7 else 14 end)));
  else raise exception 'Invalid store item'; end if;
  return price;
end;
$$;

create or replace function public.purchase_store_item(item_name text, item_kind text)
returns void language plpgsql security definer set search_path = public
as $$
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  perform public.purchase_store_item_for_user(auth.uid(),item_name,item_kind);
end;
$$;

create or replace function public.clock_in(target_flight uuid)
returns uuid language plpgsql security definer set search_path = public
as $$
declare new_id uuid;
begin
  if auth.uid() is null or not (public.current_user_is_employee() or public.current_user_has_tier(1)) then raise exception 'Accepted employee role required'; end if;
  if not exists(select 1 from public.flights where id=target_flight and status in ('Scheduled','Boarding','Departing','In Air')) then
    raise exception 'Flight is not active';
  end if;
  perform set_config('app.reason','Employee clock-in',true);
  insert into public.clock_sessions(user_id,flight_id) values(auth.uid(),target_flight) returning id into new_id;
  return new_id;
end;
$$;
create or replace function public.clock_out()
returns void language plpgsql security definer set search_path = public
as $$
begin
  perform set_config('app.reason','Employee clock-out',true);
  update public.clock_sessions set clocked_out_at=now()
  where user_id=auth.uid() and clocked_out_at is null;
  if not found then raise exception 'No open shift'; end if;
end;
$$;

create or replace function public.mark_paid(target_user uuid, note text)
returns uuid language plpgsql security definer set search_path = public
as $$
declare owed numeric; receipt uuid;
begin
  if not public.current_user_has_tier(3) then raise exception 'Employee Management tier required'; end if;
  if coalesce(trim(note),'')='' then raise exception 'A payout note is required'; end if;
  perform set_config('app.reason',note,true);
  select robux_owed into owed from public.users where id=target_user for update;
  if not found then raise exception 'User not found'; end if;
  update public.users set robux_owed=0 where id=target_user;
  insert into public.payout_receipts(user_id,amount,paid_by,note)
    values(target_user,owed,auth.uid(),note)
    returning id into receipt;
  return receipt;
end;
$$;

create or replace function public.set_user_pay_rate(target_user uuid, new_rate numeric, reason text)
returns void language plpgsql security definer set search_path = public
as $$
begin
  if not public.current_user_has_tier(3) then raise exception 'Employee Management tier required'; end if;
  if new_rate is not null and new_rate < 0 then raise exception 'Rate cannot be negative'; end if;
  if coalesce(trim(reason),'')='' then raise exception 'A reason is required'; end if;
  perform set_config('app.reason',reason,true);
  update public.users set custom_robux_rate=new_rate where id=target_user;
  if not found then raise exception 'User not found'; end if;
end;
$$;

create or replace function public.adjust_wallet_balance(target_user uuid, adjustment_amount bigint, reason text)
returns bigint language plpgsql security definer set search_path = public
as $$
declare new_balance bigint;
begin
  if auth.uid() is null or not public.current_user_has_tier(4) then raise exception 'Full Admin tier required'; end if;
  if adjustment_amount is null or adjustment_amount = 0 then raise exception 'Adjustment must be a non-zero whole-pound amount'; end if;
  if coalesce(trim(reason),'') = '' then raise exception 'A reason is required'; end if;
  if length(trim(reason)) > 300 then raise exception 'Reason must be 300 characters or fewer'; end if;
  perform set_config('app.reason',trim(reason),true);
  update public.users
    set wallet_balance = wallet_balance + adjustment_amount
    where id = target_user and wallet_balance + adjustment_amount >= 0
    returning wallet_balance into new_balance;
  if not found then
    if not exists (select 1 from public.users where id = target_user) then raise exception 'User not found'; end if;
    raise exception 'Adjustment would reduce the wallet below £0';
  end if;
  return new_balance;
end;
$$;

create or replace function public.sync_discord_roles()
returns void language plpgsql security definer set search_path = public
as $$
begin
  if auth.uid() is null or not public.current_user_has_tier(4) then raise exception 'Full Admin tier required'; end if;
  insert into public.role_sync_queue(user_id,role_key,action,source)
  select u.id,keys.role_key,'sync','admin'
  from public.users u
  cross join (
    select role_key from public.app_roles where employee_role or membership_role
    union select 'rank:'||r.rank_key from public.ranks r
      join public.app_roles ar on ar.role_key=r.department_key where ar.employee_role
    union select 'license:'||license_name from unnest(array[
      'A-350 License','A-320 License','A-380 License','B-747 License','B-787 License',
      'B-777 License','ATR-72 License','DHC-6 License','Concorde License'
    ]::text[]) as licenses(license_name)
    union select jsonb_object_keys(setting_value) from public.system_settings where setting_key in ('discord_role_ids','discord_role_names')
  ) keys
  where keys.role_key in (
    select role_key from public.app_roles where employee_role or membership_role
    union select 'rank:'||r.rank_key from public.ranks r
      join public.app_roles ar on ar.role_key=r.department_key where ar.employee_role
    union select 'license:'||license_name from unnest(array[
      'A-350 License','A-320 License','A-380 License','B-747 License','B-787 License',
      'B-777 License','ATR-72 License','DHC-6 License','Concorde License'
    ]::text[]) as licenses(license_name)
  );
end;
$$;

create or replace function public.sync_user_roles(target_user uuid)
returns void language plpgsql security definer set search_path = public
as $$
begin
  if auth.uid() is null or (target_user <> auth.uid() and not public.current_user_has_tier(4)) then
    raise exception 'You may only resync your own roles';
  end if;
  insert into public.role_sync_queue(user_id,role_key,action,source)
  select target_user,keys.role_key,'sync','admin'
  from (
    select role_key from public.app_roles where employee_role or membership_role
    union select 'rank:'||r.rank_key from public.ranks r
      join public.app_roles ar on ar.role_key=r.department_key where ar.employee_role
    union select 'license:'||license_name from unnest(array[
      'A-350 License','A-320 License','A-380 License','B-747 License','B-787 License',
      'B-777 License','ATR-72 License','DHC-6 License','Concorde License'
    ]::text[]) as licenses(license_name)
    union select jsonb_object_keys(setting_value) from public.system_settings where setting_key in ('discord_role_ids','discord_role_names')
  ) keys
  where keys.role_key in (
    select role_key from public.app_roles where employee_role or membership_role
    union select 'rank:'||r.rank_key from public.ranks r
      join public.app_roles ar on ar.role_key=r.department_key where ar.employee_role
    union select 'license:'||license_name from unnest(array[
      'A-350 License','A-320 License','A-380 License','B-747 License','B-787 License',
      'B-777 License','ATR-72 License','DHC-6 License','Concorde License'
    ]::text[]) as licenses(license_name)
  );
end;
$$;

create or replace function public.public_flight_summary(target_flight uuid)
returns jsonb language sql stable security definer set search_path = public
as $$
  select jsonb_build_object(
    'passenger_count',(select count(*) from public.bookings b where b.flight_id=f.id and b.status='Booked'),
    'class_availability',f.class_availability,
    'passenger_capacity',f.passenger_capacity
  ) from public.flights f where f.id=target_flight;
$$;

create or replace function public.get_flight_crew_candidates(required_aircraft text)
returns table(user_id uuid,display_name text,department_keys text[],licensed_aircraft text[])
language plpgsql stable security definer set search_path = public
as $$
begin
  if not public.current_user_has_tier(1) then raise exception 'Flight Host tier required'; end if;
  return query
    select u.id,
      coalesce(nullif(u.roblox_username,''),nullif(u.discord_display_name,''),'Unnamed employee'),
      coalesce((
        select array_agg(distinct mapped.role_key)
        from (
          select case ar.role_key
            when 'flight_attendant' then 'cabin_crew'
            when 'escort_pilot' then 'escorts'
            when 'coast_guard' then 'coast_guards'
            when 'boarding_agent' then 'airport_workers'
            when 'airport_worker' then 'airport_workers'
            else ar.role_key
          end as role_key
          from public.user_roles ur join public.app_roles ar on ar.id=ur.role_id
          where ur.user_id=u.id
          union
          select case r.department_key
            when 'flight_attendant' then 'cabin_crew'
            when 'escort_pilot' then 'escorts'
            when 'coast_guard' then 'coast_guards'
            when 'boarding_agent' then 'airport_workers'
            when 'airport_worker' then 'airport_workers'
            else r.department_key
          end
          from public.ranks r where r.id=u.rank_id
        ) mapped
        where mapped.role_key in ('pilot','atc','ground_operations','cabin_crew','escorts','coast_guards','airport_workers')
      ),'{}'::text[]),
      coalesce((
        select array_agg(distinct l.aircraft)
        from public.aircraft_licenses l where l.user_id=u.id
      ),'{}'::text[])
    from public.users u
    where exists (
      select 1 from public.user_roles ur join public.app_roles ar on ar.id=ur.role_id
      where ur.user_id=u.id and ar.employee_role
    ) or exists (
      select 1 from public.ranks r where r.id=u.rank_id and r.department_key <> ''
    )
    order by coalesce(nullif(u.roblox_username,''),nullif(u.discord_display_name,''),'Unnamed employee');
end;
$$;

create or replace function public.refresh_flight_crew_roster(target_flight uuid)
returns void language plpgsql security definer set search_path = public
as $$
begin
  update public.flights f set
    pilots=coalesce((select string_agg(coalesce(nullif(u.roblox_username,''),u.discord_display_name,'Unnamed employee'),', ' order by a.assignment_order)
      from public.flight_assignments a join public.users u on u.id=a.user_id where a.flight_id=target_flight and a.department_key='pilots'),''),
    atc=coalesce((select string_agg(coalesce(nullif(u.roblox_username,''),u.discord_display_name,'Unnamed employee'),', ' order by a.assignment_order)
      from public.flight_assignments a join public.users u on u.id=a.user_id where a.flight_id=target_flight and a.department_key='atc'),''),
    ground_ops=coalesce((select string_agg(coalesce(nullif(u.roblox_username,''),u.discord_display_name,'Unnamed employee'),', ' order by a.assignment_order)
      from public.flight_assignments a join public.users u on u.id=a.user_id where a.flight_id=target_flight and a.department_key='ground_operations'),''),
    cabin_crew=coalesce((select string_agg(coalesce(nullif(u.roblox_username,''),u.discord_display_name,'Unnamed employee'),', ' order by a.assignment_order)
      from public.flight_assignments a join public.users u on u.id=a.user_id where a.flight_id=target_flight and a.department_key='cabin_crew'),''),
    escorts=coalesce((select string_agg(coalesce(nullif(u.roblox_username,''),u.discord_display_name,'Unnamed employee'),', ' order by a.assignment_order)
      from public.flight_assignments a join public.users u on u.id=a.user_id where a.flight_id=target_flight and a.department_key='escorts'),''),
    coast_guards=coalesce((select string_agg(coalesce(nullif(u.roblox_username,''),u.discord_display_name,'Unnamed employee'),', ' order by a.assignment_order)
      from public.flight_assignments a join public.users u on u.id=a.user_id where a.flight_id=target_flight and a.department_key='coast_guards'),''),
    airport_workers=coalesce((select string_agg(coalesce(nullif(u.roblox_username,''),u.discord_display_name,'Unnamed employee'),', ' order by a.assignment_order)
      from public.flight_assignments a join public.users u on u.id=a.user_id where a.flight_id=target_flight and a.department_key='airport_workers'),
      '')
  where f.id=target_flight;
  update public.flights f set pilot_user_id=(
    select a.user_id from public.flight_assignments a
    where a.flight_id=target_flight and a.department_key='pilots'
    order by a.assignment_order limit 1
  ) where f.id=target_flight;
end;
$$;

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

create or replace function public.set_flight_assignments(target_flight uuid, crew_data jsonb, reason text)
returns void language plpgsql security definer set search_path = public
as $$
declare required_aircraft text;
begin
  if not public.current_user_has_tier(1) then raise exception 'Flight Host tier required'; end if;
  if trim(coalesce(reason,''))='' then raise exception 'A crew assignment reason is required'; end if;
  select f.required_license into required_aircraft from public.flights f where f.id=target_flight;
  if not found then raise exception 'Flight not found'; end if;
  perform set_config('app.reason',reason,true);
  perform public.replace_flight_crew(target_flight,crew_data,required_aircraft);
end;
$$;

create or replace function public.set_flight_status(target_flight uuid, new_status text, reason text)
returns void language plpgsql security definer set search_path = public
as $$
begin
  if not public.current_user_has_tier(1) then raise exception 'Flight Host tier required'; end if;
  if trim(coalesce(reason,''))='' then raise exception 'A status-change reason is required'; end if;
  if new_status not in ('Scheduled','Boarding','Departing','In Air','Landed','Ended','Canceled') then raise exception 'Invalid flight status'; end if;
  if new_status='Canceled' then
    perform public.cancel_flight(target_flight,reason);
    return;
  end if;
  perform set_config('app.reason',reason,true);
  update public.flights set status=new_status where id=target_flight;
  if not found then raise exception 'Flight not found'; end if;
end;
$$;

create or replace function public.approve_flight_wallet_rewards(target_flight uuid, reason text)
returns integer language plpgsql security definer set search_path = public
as $$
declare reward record; flight_status text; approved_count integer := 0;
begin
  if auth.uid() is null or not public.current_user_has_tier(1) then raise exception 'Flight Host tier required'; end if;
  if coalesce(trim(reason),'') = '' then raise exception 'An approval reason is required'; end if;
  if length(trim(reason)) > 300 then raise exception 'Reason must be 300 characters or fewer'; end if;
  select status into flight_status from public.flights where id=target_flight for update;
  if not found then raise exception 'Flight not found'; end if;
  if flight_status <> 'Ended' then raise exception 'Flight must be Ended before rewards can be approved'; end if;
  if exists (
    select 1 from public.flight_wallet_rewards
    where flight_id=target_flight and user_id=auth.uid() and status='pending'
  ) then
    raise exception 'Another Flight Host or higher must approve a batch that includes your own reward';
  end if;
  perform set_config('app.reason',trim(reason),true);
  for reward in
    select id,user_id,amount from public.flight_wallet_rewards
    where flight_id=target_flight and status='pending'
    order by user_id
    for update
  loop
    update public.users set wallet_balance=wallet_balance+reward.amount where id=reward.user_id;
    if not found then raise exception 'Reward recipient no longer exists'; end if;
    update public.flight_wallet_rewards
      set status='approved',approved_by=auth.uid(),approved_at=now(),approval_reason=trim(reason)
      where id=reward.id and status='pending';
    if not found then raise exception 'Reward batch changed during approval; retry'; end if;
    approved_count := approved_count + 1;
  end loop;
  if approved_count=0 then raise exception 'No pending rewards are available for this flight'; end if;
  return approved_count;
end;
$$;

create or replace function public.set_flight_host_info(target_flight uuid, new_host_info text, reason text)
returns void language plpgsql security definer set search_path = public
as $$
begin
  if auth.uid() is null or not public.current_user_has_tier(4) then raise exception 'Full Admin tier required'; end if;
  if trim(coalesce(reason,''))='' then raise exception 'A reason is required'; end if;
  if length(coalesce(new_host_info,'')) > 1000 then raise exception 'Flight host information must be 1000 characters or fewer'; end if;
  perform set_config('app.reason',reason,true);
  update public.flights set host_info=coalesce(new_host_info,'') where id=target_flight;
  if not found then raise exception 'Flight not found'; end if;
end;
$$;

create or replace function public.set_application_open(role_name text, is_open boolean, reason text)
returns void language plpgsql security definer set search_path = public
as $$
begin
  if not public.current_user_has_tier(2) then raise exception 'HR tier required'; end if;
  if role_name not in ('Pilot','Air Traffic Control (ATC)','Ground Operations','Flight Attendant','Escort Pilot','Coast Guard','Boarding Agent') then raise exception 'Unknown application role'; end if;
  if trim(coalesce(reason,''))='' then raise exception 'A reason is required'; end if;
  perform set_config('app.reason',reason,true);
  update public.system_settings set setting_value=to_jsonb(is_open),updated_by=auth.uid(),updated_at=now()
    where setting_key='application_open_'||role_name;
  if not found then raise exception 'Application setting not found'; end if;
end;
$$;

create or replace function public.set_system_setting(setting_name text, setting_value jsonb, reason text)
returns void language plpgsql security definer set search_path = public
as $$
declare entry record; category_entry record; menu_item record; numeric_value numeric; config_key text; field_name text;
begin
  if not public.current_user_has_tier(4) then raise exception 'Full Admin tier required'; end if;
  if trim(coalesce(reason,''))='' then raise exception 'A reason is required'; end if;
  if setting_name in ('base_robux_rate','reapply_cooldown_days','shift_safety_cap_hours','ticket_expiry_days','charter_expiry_days') then
    if jsonb_typeof(setting_value)<>'number' then raise exception 'Setting must be a JSON number'; end if;
    numeric_value := (setting_value #>> '{}')::numeric;
    if numeric_value<0 or (setting_name in ('ticket_expiry_days','charter_expiry_days','shift_safety_cap_hours') and numeric_value=0)
       or (setting_name in ('reapply_cooldown_days','ticket_expiry_days','charter_expiry_days') and numeric_value<>trunc(numeric_value)) then
      raise exception 'Setting value is outside its valid range';
    end if;
  elsif setting_name='inflight_menu' then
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
  elsif setting_name='membership_tiers' then
    if jsonb_typeof(setting_value)<>'object' then raise exception 'Membership settings must be a JSON object'; end if;
    foreach config_key in array array['frequent_flyer','executive_club','vip_member_status'] loop
      if jsonb_typeof(setting_value->config_key)<>'object' then raise exception 'All three membership tiers must be configured'; end if;
      foreach field_name in array array[
        'price','duration_days','ticket_discount_percent','charter_discount_percent',
        'class_ticket_expiry_days','charter_ticket_expiry_days','work_daily_bonus_percent',
        'weekly_free_ticket_cooldown_days','reward_amount','reward_interval_hours','reward_cap'
      ] loop
        if jsonb_typeof(setting_value->config_key->field_name) is distinct from 'number' then
          raise exception 'Missing numeric membership setting % for %',field_name,config_key;
        end if;
      end loop;
      if (setting_value->config_key->>'price')::numeric<=0
        or (setting_value->config_key->>'duration_days')::numeric<=0
        or (setting_value->config_key->>'duration_days')::numeric<>trunc((setting_value->config_key->>'duration_days')::numeric)
        or (setting_value->config_key->>'price')::numeric<>trunc((setting_value->config_key->>'price')::numeric)
        or (setting_value->config_key->>'ticket_discount_percent')::numeric not between 0 and 100
        or (setting_value->config_key->>'charter_discount_percent')::numeric not between 0 and 100
        or (setting_value->config_key->>'class_ticket_expiry_days')::numeric<=0
        or (setting_value->config_key->>'class_ticket_expiry_days')::numeric<>trunc((setting_value->config_key->>'class_ticket_expiry_days')::numeric)
        or (setting_value->config_key->>'charter_ticket_expiry_days')::numeric<=0
        or (setting_value->config_key->>'charter_ticket_expiry_days')::numeric<>trunc((setting_value->config_key->>'charter_ticket_expiry_days')::numeric)
        or (setting_value->config_key->>'work_daily_bonus_percent')::numeric not between 0 and 100
        or (setting_value->config_key->>'weekly_free_ticket_cooldown_days')::numeric<0
        or (setting_value->config_key->>'weekly_free_ticket_cooldown_days')::numeric<>trunc((setting_value->config_key->>'weekly_free_ticket_cooldown_days')::numeric)
        or (setting_value->config_key->>'reward_amount')::numeric<0
        or (setting_value->config_key->>'reward_amount')::numeric<>trunc((setting_value->config_key->>'reward_amount')::numeric)
        or (setting_value->config_key->>'reward_interval_hours')::numeric<0
        or (setting_value->config_key->>'reward_interval_hours')::numeric<>trunc((setting_value->config_key->>'reward_interval_hours')::numeric)
        or (setting_value->config_key->>'reward_cap')::numeric<0 then
        raise exception 'Membership prices, durations, discounts, and limits are outside their valid ranges';
      end if;
    end loop;
    if (setting_value->'vip_member_status'->>'reward_amount')::numeric>0 and
       ((setting_value->'vip_member_status'->>'reward_interval_hours')::numeric<=0 or
        (setting_value->'vip_member_status'->>'reward_cap')::numeric<(setting_value->'vip_member_status'->>'reward_amount')::numeric) then
      raise exception 'VIP payout interval and cap must accommodate at least one reward';
    end if;
  elsif setting_name in ('rank_rates','class_unlock_prices','ticket_prices','charter_tickets','vip_membership') then
    if jsonb_typeof(setting_value)<>'object' then raise exception 'Price and rank settings must be JSON objects'; end if;
    for entry in select key,value from jsonb_each(setting_value) loop
      if setting_name='charter_tickets' and jsonb_typeof(entry.value)='null' then continue; end if;
      if jsonb_typeof(entry.value)<>'number' or (entry.value #>> '{}')::numeric<0 then
        raise exception 'Every configured rate or price must be a non-negative number';
      end if;
    end loop;
    if setting_name='vip_membership' then
      foreach config_key in array array['price','duration_days','reward_amount','reward_interval_hours','reward_cap'] loop
        if jsonb_typeof(setting_value->config_key) is distinct from 'number' then
          raise exception 'VIP membership settings require all five numeric fields';
        end if;
        numeric_value := (setting_value->>config_key)::numeric;
        if numeric_value<=0 or numeric_value<>trunc(numeric_value) then
          raise exception 'VIP membership values must be positive whole numbers';
        end if;
      end loop;
      if (setting_value->>'reward_cap')::numeric < (setting_value->>'reward_amount')::numeric then
        raise exception 'VIP reward cap must be at least one reward amount';
      end if;
    end if;
  elsif setting_name in ('discord_role_ids','discord_channel_ids','discord_role_names') then
    if jsonb_typeof(setting_value)<>'object' then raise exception 'Discord integration settings must be JSON objects'; end if;
    if exists(select 1 from jsonb_each(setting_value) e where jsonb_typeof(e.value)<>'string') then
      raise exception 'Discord integration values must be strings';
    end if;
  elsif setting_name like 'application_open_%' then
    if jsonb_typeof(setting_value)<>'boolean' then raise exception 'Application settings must be JSON booleans'; end if;
  else
    raise exception 'Unknown system setting';
  end if;
  perform set_config('app.reason',reason,true);
  update public.system_settings set setting_value=$2,updated_by=auth.uid(),updated_at=now()
    where setting_key=setting_name;
  if not found then raise exception 'Setting not found'; end if;
end;
$$;

create or replace function public.manage_employee(target_user uuid, action_name text, value text, reason text)
returns void language plpgsql security definer set search_path = public
as $$
begin
  if not public.current_user_has_tier(3) then raise exception 'Employee Management tier required'; end if;
  if trim(coalesce(reason,''))='' then raise exception 'A reason is required'; end if;
  perform set_config('app.reason',reason,true);
  if action_name='set_rank' then
    update public.users set rank_id=nullif(trim(coalesce(value,'')),'')::uuid where id=target_user;
    if not found then raise exception 'Employee not found'; end if;
  elsif action_name='add_license' then
    if trim(coalesce(value,'')) not in (
      'A-350 License','A-320 License','A-380 License','B-747 License','B-787 License',
      'B-777 License','ATR-72 License','DHC-6 License','Concorde License'
    ) then
      raise exception 'Unknown aircraft license';
    end if;
    insert into public.aircraft_licenses(user_id,aircraft,granted_by) values(target_user,trim(value),auth.uid())
    on conflict(user_id,aircraft) do nothing;
  elsif action_name='remove_license' then
    delete from public.aircraft_licenses where id=value::uuid;
    if not found then raise exception 'License not found'; end if;
  else raise exception 'Unsupported employee operation'; end if;
end;
$$;

create or replace function public.set_member_staff_tier(target_user uuid, target_tier smallint, reason text)
returns void language plpgsql security definer set search_path = public
as $$
declare target_role_key text; target_role_id uuid;
begin
  if auth.uid() is null or not public.current_user_has_tier(4) then raise exception 'Full Admin tier required'; end if;
  if target_user is null or target_user=auth.uid() then raise exception 'Choose another member; you cannot change your own staff access'; end if;
  if target_tier is null or target_tier not between 0 and 4 then raise exception 'Choose a staff tier from 0 to 4'; end if;
  if trim(coalesce(reason,''))='' then raise exception 'A reason is required'; end if;
  if length(trim(reason))>300 then raise exception 'Reason must be 300 characters or fewer'; end if;
  perform 1 from public.users u where u.id=target_user for update;
  if not found then raise exception 'Member not found'; end if;

  perform set_config('app.reason',trim(reason),true);
  delete from public.user_roles ur
  using public.app_roles ar
  where ur.user_id=target_user and ur.role_id=ar.id and ar.staff_tier>0;

  if target_tier=0 then return; end if;
  target_role_key := case target_tier
    when 1 then 'flight_host'
    when 2 then 'hr'
    when 3 then 'employee_manager'
    when 4 then 'full_admin'
  end;
  select ar.id into target_role_id from public.app_roles ar
  where ar.role_key=target_role_key and ar.staff_tier=target_tier;
  if target_role_id is null then raise exception 'Staff tier role % is missing', target_role_key; end if;
  insert into public.user_roles(user_id,role_id,source,granted_by)
  values(target_user,target_role_id,'admin',auth.uid());
end;
$$;

create or replace function public.adjust_clock_session(session_id uuid, new_clocked_in_at timestamptz, new_clocked_out_at timestamptz, reason text)
returns void language plpgsql security definer set search_path = public
as $$
declare s public.clock_sessions%rowtype; mins integer; rate numeric; earned numeric;
begin
  if not public.current_user_has_tier(3) then raise exception 'Employee Management tier required'; end if;
  if trim(coalesce(reason,''))='' then raise exception 'A reason is required'; end if;
  perform set_config('app.reason',reason,true);
  select * into s from public.clock_sessions where id=session_id for update;
  if not found then raise exception 'Shift not found'; end if;
  if new_clocked_out_at is not null and new_clocked_out_at < new_clocked_in_at then raise exception 'Clock-out must be after clock-in'; end if;
  if s.clocked_out_at is null then
    update public.clock_sessions set clocked_in_at=new_clocked_in_at,clocked_out_at=new_clocked_out_at,
      adjusted_by=auth.uid(),adjustment_reason=reason where id=session_id;
  else
    if new_clocked_out_at is null then
      mins := 0;
      earned := 0;
    else
      mins := floor(extract(epoch from (new_clocked_out_at-new_clocked_in_at))/60)::integer;
      earned := ceil(mins::numeric*public.effective_robux_rate(s.user_id)/60);
    end if;
    rate := public.effective_robux_rate(s.user_id);
    update public.users set
      robux_owed=greatest(0,robux_owed-coalesce(s.robux_earned,0)+earned),
      total_robux_earned=greatest(0,total_robux_earned-coalesce(s.robux_earned,0)+earned),
      total_flight_minutes=greatest(0,total_flight_minutes-coalesce(s.minutes_worked,0)+mins)
    where id=s.user_id;
    update public.clock_sessions set clocked_in_at=new_clocked_in_at,clocked_out_at=new_clocked_out_at,
      minutes_worked=case when new_clocked_out_at is null then null else mins end,
      effective_robux_rate=rate,robux_earned=earned,adjusted_by=auth.uid(),adjustment_reason=reason where id=session_id;
  end if;
end;
$$;

create or replace function public.claim_jet_request(request_id uuid, reason text)
returns void language plpgsql security definer set search_path = public
as $$
begin
  if not public.current_user_has_tier(1) then raise exception 'Flight Host tier required'; end if;
  if trim(coalesce(reason,''))='' then raise exception 'A claim note is required'; end if;
  perform set_config('app.reason',reason,true);
  update public.private_jet_requests set status='Claimed',claimed_by=auth.uid(),claimed_at=now()
    where id=request_id and status='Pending';
  if not found then raise exception 'Request is no longer pending'; end if;
end;
$$;

create or replace function public.get_jet_request_queue()
returns table(request_id uuid,user_id uuid,display_name text,jet_name text,requested_at timestamptz,priority boolean)
language plpgsql stable security definer set search_path=public
as $$
begin
  if not public.current_user_has_tier(1) then raise exception 'Flight Host tier required'; end if;
  return query select p.id,p.user_id,
    coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member'),
    p.jet_name,p.requested_at,
    exists(select 1 from public.vip_memberships m where m.user_id=p.user_id
      and m.membership_tier='vip_member_status' and m.expires_at>now())
  from public.private_jet_requests p join public.users u on u.id=p.user_id
  where p.status='Pending'
  order by exists(select 1 from public.vip_memberships m where m.user_id=p.user_id
    and m.membership_tier='vip_member_status' and m.expires_at>now()) desc,p.requested_at;
end;
$$;

create or replace function public.cancel_jet_request(request_id uuid,reason text)
returns void language plpgsql security definer set search_path=public
as $$
declare request public.private_jet_requests%rowtype;
begin
  if not public.current_user_has_tier(1) then raise exception 'Flight Host tier required'; end if;
  if coalesce(trim(reason),'')='' then raise exception 'A cancellation reason is required'; end if;
  select * into request from public.private_jet_requests where id=request_id for update;
  if not found or request.status not in ('Pending','Claimed') then raise exception 'Charter request cannot be canceled'; end if;
  if request.ticket_id is null then raise exception 'The charter ticket is no longer available for refund'; end if;
  perform set_config('app.reason',reason,true);
  update public.ticket_inventory set used_at=null,booking_id=null where id=request.ticket_id;
  if not found then raise exception 'The charter ticket is no longer available for refund'; end if;
  update public.private_jet_requests set status='Canceled' where id=request.id;
end;
$$;

create or replace function public.cancel_my_jet_request(request_id uuid)
returns bigint language plpgsql security definer set search_path=public
as $$
declare request public.private_jet_requests%rowtype; ticket public.ticket_inventory%rowtype; refund bigint;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  select * into request from public.private_jet_requests
    where id=request_id and user_id=auth.uid() and status='Pending' for update;
  if not found then raise exception 'Pending charter request not found'; end if;
  select * into ticket from public.ticket_inventory where id=request.ticket_id for update;
  if not found then raise exception 'The charter ticket is no longer available'; end if;
  refund:=round(coalesce(ticket.purchase_price,0)*0.25)::bigint;
  perform set_config('app.reason','Passenger canceled charter request; 25% ticket-price refund',true);
  update public.private_jet_requests set status='Canceled' where id=request.id;
  update public.users set wallet_balance=wallet_balance+refund where id=auth.uid();
  return refund;
end;
$$;

create or replace function public.request_private_jet(ticket_id uuid)
returns uuid language plpgsql security definer set search_path = public
as $$
declare t public.ticket_inventory%rowtype; request uuid;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  select * into t from public.ticket_inventory where id=ticket_id and user_id=auth.uid()
    and ticket_kind='charter' and used_at is null and expires_at>now() for update;
  if not found then raise exception 'Valid charter ticket not found'; end if;
  insert into public.private_jet_requests(user_id,ticket_id,jet_name) values(auth.uid(),t.id,t.ticket_name) returning id into request;
  update public.ticket_inventory set used_at=now() where id=t.id;
  return request;
end;
$$;

create or replace function public.get_open_shift_review()
returns table(session_id uuid,user_id uuid,flight_id uuid,clocked_in_at timestamptz,over_safety_cap boolean)
language plpgsql stable security definer set search_path = public
as $$
begin
  if not public.current_user_has_tier(3) then raise exception 'Employee Management tier required'; end if;
  return query select v.id,v.user_id,v.flight_id,v.clocked_in_at,v.over_safety_cap from public.open_shift_review v;
end;
$$;

create or replace function public.get_my_effective_robux_rate()
returns numeric language plpgsql stable security definer set search_path = public
as $$
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  return public.effective_robux_rate(auth.uid());
end;
$$;

create or replace function public.get_staff_directory()
returns table(user_id uuid,roblox_username text,discord_display_name text,rank_name text)
language plpgsql stable security definer set search_path = public
as $$
begin
  if not public.current_user_has_tier(1) then raise exception 'Staff role required'; end if;
  return query select u.id,u.roblox_username,u.discord_display_name,r.display_name
    from public.users u left join public.ranks r on r.id=u.rank_id;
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

create or replace function public.search_audit_logs(search_text text, page_limit integer, page_offset integer)
returns table(log_id bigint,actor_user_id uuid,actor_name text,occurred_at timestamptz,
  target_type text,target_id text,target_name text,field_changed text,old_value jsonb,new_value jsonb,reason_note text)
language plpgsql stable security definer set search_path = public
as $$
begin
  if not public.current_user_has_tier(4) then raise exception 'Full Admin tier required'; end if;
  return query select l.id,l.actor_user_id,
    coalesce(nullif(trim(actor.roblox_username),''),nullif(trim(actor.discord_display_name),''),
      case when l.actor_user_id is null then 'System' else 'Unknown user' end),
    l.occurred_at,l.target_type,l.target_id,
    case
      when l.target_type in ('users','user_roles','applications','vip_memberships') then
        coalesce(nullif(trim(target_user.roblox_username),''),nullif(trim(target_user.discord_display_name),''),
          case when l.target_type='applications' then 'Application applicant' else 'Unknown user' end)
      when l.target_type='flights' then coalesce(f.flight_number,'Flight')
      else l.target_type
    end,
    l.field_changed,l.old_value,l.new_value,l.reason_note
    from public.audit_logs l
    left join public.users actor on actor.id=l.actor_user_id
    left join public.applications app on l.target_type='applications' and app.id::text=l.target_id
    left join public.vip_memberships membership on l.target_type='vip_memberships' and membership.id::text=l.target_id
    left join public.users target_user on target_user.id::text=case
      when l.target_type in ('users','user_roles') then l.target_id
      when l.target_type='applications' then coalesce(app.user_id::text,l.old_value->>'user_id',l.new_value->>'user_id')
      when l.target_type='vip_memberships' then coalesce(membership.user_id::text,l.old_value->>'user_id',l.new_value->>'user_id')
      else null
    end
    left join public.flights f on l.target_type='flights' and f.id::text=l.target_id
    where coalesce(search_text,'')='' or concat_ws(' ',l.actor_user_id::text,
      actor.roblox_username,actor.discord_display_name,target_user.roblox_username,target_user.discord_display_name,
      l.target_type,l.target_id,l.field_changed,l.old_value::text,l.new_value::text,l.reason_note)
      ilike '%'||search_text||'%'
    order by l.occurred_at desc,l.id desc
    limit least(greatest(page_limit,1),200) offset greatest(page_offset,0);
end;
$$;

create or replace function public.get_bot_health()
returns table(bot_online boolean,last_heartbeat_at timestamptz,discord_guild_id text,
  role_waiting bigint,role_failed bigint,flight_waiting bigint,flight_failed bigint,
  last_successful_sync timestamptz,latest_error text)
language plpgsql stable security definer set search_path = public
as $$
begin
  if not public.current_user_has_tier(4) then raise exception 'Full Admin tier required'; end if;
  return query
    select coalesce(h.discord_connected and h.heartbeat_at >= now() - make_interval(secs => greatest(coalesce(h.poll_interval_seconds,10)*3,60)),false),
      h.heartbeat_at,h.discord_guild_id,
      (select count(*)::bigint from public.role_sync_queue q where q.status in ('pending','processing')),
      (select count(*)::bigint from public.role_sync_queue q where q.status='failed'),
      (select count(*)::bigint from public.flight_sync_queue q where q.status in ('pending','processing')),
      (select count(*)::bigint from public.flight_sync_queue q where q.status='failed'),
      (select max(done.processed_at) from (
        select q.processed_at from public.role_sync_queue q where q.status='done'
        union all
        select q.processed_at from public.flight_sync_queue q where q.status='done'
      ) done),
      (select failed.error_message from (
        select q.error_message,q.created_at from public.role_sync_queue q where q.status='failed'
        union all
        select q.error_message,q.created_at from public.flight_sync_queue q where q.status='failed'
      ) failed where failed.error_message is not null order by failed.created_at desc limit 1)
    from (values (1)) seed(dummy)
    left join public.bot_heartbeats h on h.bot_key='primary';
end;
$$;

create or replace function public.get_licensed_pilots(required_aircraft text)
returns table(user_id uuid,display_name text,roblox_username text)
language plpgsql stable security definer set search_path = public
as $$
begin
  if not public.current_user_has_tier(1) then raise exception 'Flight Host tier required'; end if;
  return query select u.id,coalesce(u.discord_display_name,u.roblox_username),u.roblox_username
    from public.aircraft_licenses l join public.users u on u.id=l.user_id
    where l.aircraft=required_aircraft order by u.discord_display_name;
end;
$$;

create or replace function public.bot_sync_discord_member(
  discord_id text, role_keys text[], rank_name text, managed_role_keys text[]
)
returns void language plpgsql security definer set search_path = public
as $$
declare target uuid; key text;
begin
  if role_keys is null or managed_role_keys is null then
    raise exception 'Role sync keys are required';
  end if;
  if exists (
    select 1 from unnest(managed_role_keys) requested(role_key)
    where not (
      exists (select 1 from public.app_roles ar where ar.role_key=requested.role_key and (ar.employee_role or ar.membership_role))
      or exists (
        select 1 from public.ranks r join public.app_roles ar on ar.role_key=r.department_key
        where ('rank:'||r.rank_key)=requested.role_key and ar.employee_role
      )
      or requested.role_key=any(array[
        'license:A-350 License','license:A-320 License','license:A-380 License',
        'license:B-747 License','license:B-787 License','license:B-777 License',
        'license:ATR-72 License','license:DHC-6 License','license:Concorde License'
      ]::text[])
    )
  ) then
    raise exception 'Only employee roles, employee ranks, and aircraft licenses may be managed by Discord sync';
  end if;
  if exists (
    select 1 from unnest(role_keys) requested(role_key)
    where not (requested.role_key = any(managed_role_keys))
  ) then
    raise exception 'Cannot sync an unmanaged Discord role';
  end if;
  select id into target from public.users where discord_user_id=discord_id;
  if target is null then
    raise exception 'Discord user is not linked to a portal account';
  end if;
  if rank_name is not null and not exists (
    select 1 from public.ranks r join public.app_roles ar on ar.role_key=r.department_key
    where r.rank_key=rank_name and ar.employee_role
  ) then
    raise exception 'Only employee ranks may be synchronized from Discord';
  end if;
  perform set_config('app.role_sync_source','discord_bot',true);
  perform set_config('app.reason','Discord aircraft-license role sync',true);
  delete from public.user_roles where user_id=target
    and role_id in (
      select id from public.app_roles where role_key=any(managed_role_keys) and (employee_role or membership_role)
    )
    and not exists (
      select 1 from public.app_roles
      where id=public.user_roles.role_id and role_key=any(role_keys) and (employee_role or membership_role)
    );
  foreach key in array role_keys loop
    insert into public.user_roles(user_id,role_id,source)
    select target,id,'discord' from public.app_roles where role_key=key and (employee_role or membership_role)
    on conflict(user_id,role_id) do update set source='discord';
  end loop;
  delete from public.aircraft_licenses al
    where al.user_id=target
      and ('license:'||al.aircraft)=any(managed_role_keys)
      and not (('license:'||al.aircraft)=any(role_keys));
  insert into public.aircraft_licenses(user_id,aircraft)
    select target,substring(requested.role_key from 9)
    from unnest(role_keys) requested(role_key)
    where requested.role_key=any(array[
      'license:A-350 License','license:A-320 License','license:A-380 License',
      'license:B-747 License','license:B-787 License','license:B-777 License',
      'license:ATR-72 License','license:DHC-6 License','license:Concorde License'
    ]::text[])
    on conflict(user_id,aircraft) do nothing;
  if rank_name is not null then
    update public.users
      set rank_id=(select id from public.ranks where rank_key=rank_name)
      where id=target;
  else
    update public.users u set rank_id=null
      where u.id=target and exists (
        select 1 from public.ranks r
        where r.id=u.rank_id and ('rank:'||r.rank_key)=any(managed_role_keys)
      );
  end if;
end;
$$;

create or replace function public.bot_claim_reward(discord_id text, reward_action text)
returns jsonb language plpgsql security definer set search_path = public
as $$
declare uid uuid; cooldown interval; last_used timestamptz; reward bigint;
  active_tier text; bonus_percent numeric;
begin
  if reward_action not in ('work','daily') then raise exception 'Invalid reward'; end if;
  perform pg_advisory_xact_lock(hashtext(discord_id||':'||reward_action));
  select id into uid from public.users where discord_user_id=discord_id for update;
  if uid is null then raise exception 'Link Discord account by signing in to the website first'; end if;
  cooldown := case when reward_action='work' then interval '1 hour' else interval '24 hours' end;
  select last_used_at into last_used from public.bot_economy_cooldowns where discord_user_id=discord_id and action=reward_action;
  if last_used is not null and last_used+cooldown>now() then
    return jsonb_build_object('ok',false,'retry_at',last_used+cooldown);
  end if;
  reward := case when reward_action='work' then 50+floor(random()*51)::integer else 300+floor(random()*201)::integer end;
  select membership_tier into active_tier from public.vip_memberships
    where user_id=uid and expires_at>now() order by expires_at desc limit 1;
  if active_tier is not null then
    select (setting_value->active_tier->>'work_daily_bonus_percent')::numeric into bonus_percent
      from public.system_settings where setting_key='membership_tiers';
    reward := round(reward*(100+coalesce(bonus_percent,0))/100)::bigint;
  end if;
  insert into public.bot_economy_cooldowns(discord_user_id,action,last_used_at) values(discord_id,reward_action,now())
    on conflict(discord_user_id,action) do update set last_used_at=excluded.last_used_at;
  update public.users set wallet_balance=wallet_balance+reward where id=uid;
  return jsonb_build_object('ok',true,'reward',reward);
end;
$$;

create or replace function public.bot_transfer_wallet(from_discord_id text, to_discord_id text, amount bigint)
returns void language plpgsql security definer set search_path = public
as $$
declare sender uuid; recipient uuid;
begin
  if amount<=0 or from_discord_id=to_discord_id then raise exception 'Invalid transfer'; end if;
  select id into sender from public.users where discord_user_id=from_discord_id;
  select id into recipient from public.users where discord_user_id=to_discord_id;
  if sender is null or recipient is null then raise exception 'Both users must link their Discord accounts on the website'; end if;
  perform 1 from public.users where id in (sender,recipient) order by id for update;
  update public.users set wallet_balance=wallet_balance-amount where id=sender and wallet_balance>=amount;
  if not found then raise exception 'Insufficient balance'; end if;
  update public.users set wallet_balance=wallet_balance+amount where id=recipient;
end;
$$;

create or replace function public.bot_purchase_store_item(discord_id text, item_name text, item_kind text)
returns void language plpgsql security definer set search_path = public
as $$
declare uid uuid;
begin
  select id into uid from public.users where discord_user_id=discord_id;
  if uid is null then raise exception 'Link your Discord account on the website first'; end if;
  perform public.purchase_store_item_for_user(uid,item_name,item_kind);
end;
$$;

create or replace function public.claim_vip_reward_for_user(target_user uuid)
returns jsonb language plpgsql security definer set search_path = public
as $$
declare membership public.vip_memberships%rowtype; settings jsonb; reward_amount bigint; reward_cap bigint; reward bigint;
  interval_hours integer; retry_at timestamptz;
begin
  select * into membership from public.vip_memberships
  where user_id=target_user and expires_at>now()
  order by expires_at desc limit 1 for update;
  if not found then raise exception 'No active VIP membership'; end if;
  select setting_value->'vip_member_status' into settings from public.system_settings where setting_key='membership_tiers';
  if settings is null then raise exception 'VIP membership is not configured'; end if;
  reward_amount := (settings->>'reward_amount')::bigint;
  reward_cap := (settings->>'reward_cap')::bigint;
  interval_hours := (settings->>'reward_interval_hours')::integer;
  if membership.total_earned >= reward_cap then
    return jsonb_build_object('ok',false,'message','VIP reward cap reached','total_earned',membership.total_earned,'reward_cap',reward_cap);
  end if;
  if membership.last_claim_at is not null then
    retry_at := membership.last_claim_at + make_interval(hours=>interval_hours);
    if retry_at>now() then return jsonb_build_object('ok',false,'retry_at',retry_at); end if;
  end if;
  reward := least(reward_amount,reward_cap-membership.total_earned);
  update public.vip_memberships set last_claim_at=now(),total_earned=total_earned+reward
    where id=membership.id;
  update public.users set wallet_balance=wallet_balance+reward where id=target_user;
  return jsonb_build_object('ok',true,'reward',reward,'total_earned',membership.total_earned+reward,
    'reward_cap',reward_cap,'expires_at',membership.expires_at);
end;
$$;

create or replace function public.claim_executive_weekly_ticket(requested_class text)
returns jsonb language plpgsql security definer set search_path = public
as $$
declare membership public.vip_memberships%rowtype; config jsonb; ticket_days integer;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  select * into membership from public.vip_memberships
    where user_id=auth.uid() and membership_tier='executive_club' and expires_at>now()
    order by expires_at desc limit 1 for update;
  if not found then raise exception 'An active Executive Club membership is required'; end if;
  select setting_value->'executive_club' into config from public.system_settings where setting_key='membership_tiers';
  if membership.last_weekly_ticket_at is not null and
    membership.last_weekly_ticket_at + make_interval(days=>(config->>'weekly_free_ticket_cooldown_days')::integer)>now() then
    return jsonb_build_object('ok',false,'retry_at',membership.last_weekly_ticket_at+
      make_interval(days=>(config->>'weekly_free_ticket_cooldown_days')::integer));
  end if;
  if requested_class not in ('Economy','Premium Economy') then raise exception 'Choose Economy or Premium Economy'; end if;
  if not exists(select 1 from public.class_unlocks where user_id=auth.uid() and class_name=requested_class) then
    raise exception 'Unlock this class before claiming its free ticket';
  end if;
  select (setting_value #>> '{}')::integer into ticket_days
    from public.system_settings where setting_key='ticket_expiry_days';
  perform set_config('app.reason','Executive Club weekly free ticket claimed',true);
  insert into public.ticket_inventory(user_id,ticket_kind,ticket_name,purchase_price,expires_at)
    values(auth.uid(),'class',requested_class,0,now()+make_interval(days=>coalesce(ticket_days,7)));
  update public.vip_memberships set last_weekly_ticket_at=now() where id=membership.id;
  return jsonb_build_object('ok',true,'ticket_name',requested_class,
    'next_claim_at',now()+make_interval(days=>(config->>'weekly_free_ticket_cooldown_days')::integer));
end;
$$;

create or replace function public.claim_vip_reward()
returns jsonb language plpgsql security definer set search_path = public
as $$
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  return public.claim_vip_reward_for_user(auth.uid());
end;
$$;

create or replace function public.bot_claim_vip_reward(discord_id text)
returns jsonb language plpgsql security definer set search_path = public
as $$
declare target_user uuid;
begin
  select id into target_user from public.users where discord_user_id=discord_id;
  if target_user is null then raise exception 'Link your Discord account on the website first'; end if;
  return public.claim_vip_reward_for_user(target_user);
end;
$$;

create or replace function public.bot_reconcile_expired_ticket_roles()
returns void language plpgsql security definer set search_path = public
as $$
begin
  with expired as (
    update public.ticket_inventory
    set expiry_role_sync_queued_at=now()
    where used_at is null and expires_at<=now() and expiry_role_sync_queued_at is null
    returning user_id,ticket_kind,ticket_name
  )
  insert into public.role_sync_queue(user_id,role_key,action,source)
  select distinct user_id,
    case when ticket_kind='class' then 'ticket:' else 'charter:' end || ticket_name,
    'sync','admin'
  from expired;
end;
$$;

create or replace function public.bot_reconcile_expired_vip_roles()
returns void language plpgsql security definer set search_path = public
as $$
begin
  with expired as (
    update public.vip_memberships
    set expiry_role_sync_queued_at=now()
    where expires_at<=now() and expiry_role_sync_queued_at is null
    returning user_id,membership_tier
  )
  insert into public.role_sync_queue(user_id,role_key,action,source)
  select distinct user_id,case membership_tier
    when 'executive_club' then 'executive_club' else 'vip' end,'sync','admin'
  from expired;
end;
$$;

alter table public.ranks enable row level security;
alter table public.app_roles enable row level security;
alter table public.users enable row level security;
alter table public.user_roles enable row level security;
alter table public.system_settings enable row level security;
alter table public.flights enable row level security;
alter table public.flight_assignments enable row level security;
alter table public.flight_wallet_rewards enable row level security;
alter table public.ticket_inventory enable row level security;
alter table public.class_unlocks enable row level security;
alter table public.bookings enable row level security;
alter table public.flight_menu_orders enable row level security;
alter table public.clock_sessions enable row level security;
alter table public.applications enable row level security;
alter table public.role_sync_queue enable row level security;
alter table public.flight_sync_queue enable row level security;
alter table public.flight_event_cleanup_queue enable row level security;
alter table public.bot_heartbeats enable row level security;
alter table public.flycorex_migration_archive enable row level security;
alter table public.payout_receipts enable row level security;
alter table public.audit_logs enable row level security;
alter table public.private_jet_requests enable row level security;
alter table public.aircraft_licenses enable row level security;
alter table public.bot_economy_cooldowns enable row level security;
alter table public.vip_memberships enable row level security;
alter table public.passenger_miles_balances enable row level security;
alter table public.passenger_miles_ledger enable row level security;
alter table public.passenger_badges enable row level security;

create policy "Ranks are public" on public.ranks for select using (true);
create policy "Role catalog is public" on public.app_roles for select using (true);
create policy "Users read self or staff" on public.users for select using (id=auth.uid() or public.current_user_has_tier(3));
create policy "Users update own profile" on public.users for update using (id=auth.uid()) with check (id=auth.uid());
revoke update on public.users from authenticated;
grant update (roblox_username) on public.users to authenticated;
create policy "User roles visible to self or staff" on public.user_roles for select using (user_id=auth.uid() or public.current_user_has_tier(3));
create policy "Tier four manages user roles" on public.user_roles for all using (public.current_user_has_tier(4)) with check (public.current_user_has_tier(4));
create policy "Settings public read" on public.system_settings for select using (true);
create policy "Tier four manages settings" on public.system_settings for all using (public.current_user_has_tier(4)) with check (public.current_user_has_tier(4));
create policy "Flights public read" on public.flights for select using (true);
create policy "Tier one manages flights" on public.flights for all using (public.current_user_has_tier(1)) with check (public.current_user_has_tier(1));
create policy "Flight Host crew assignments read" on public.flight_assignments for select using (public.current_user_has_tier(1));
create policy "Flight hosts read wallet reward queue" on public.flight_wallet_rewards for select using (public.current_user_has_tier(1));
create policy "Inventory self or staff read" on public.ticket_inventory for select using (user_id=auth.uid() or public.current_user_has_tier(3));
create policy "VIP membership self or staff read" on public.vip_memberships for select using (user_id=auth.uid() or public.current_user_has_tier(3));
create policy "Passenger miles balance self or staff read" on public.passenger_miles_balances for select using (user_id=auth.uid() or public.current_user_has_tier(3));
create policy "Passenger miles ledger self or staff read" on public.passenger_miles_ledger for select using (user_id=auth.uid() or public.current_user_has_tier(3));
create policy "Passenger badges self or staff read" on public.passenger_badges for select using (user_id=auth.uid() or public.current_user_has_tier(3));
create policy "Class unlock self read" on public.class_unlocks for select using (user_id=auth.uid() or public.current_user_has_tier(3));
create policy "Bookings public manifests and self" on public.bookings for select
  using (user_id=auth.uid() or public.current_user_is_employee() or public.current_user_has_tier(1));
create policy "Flight menu orders self or assigned crew read" on public.flight_menu_orders for select
  using (user_id=auth.uid() or public.current_user_has_tier(1) or exists(
    select 1 from public.flight_assignments fa where fa.flight_id=flight_menu_orders.flight_id and fa.user_id=auth.uid()
  ));
create policy "Shifts self or staff read" on public.clock_sessions for select using (user_id=auth.uid() or public.current_user_has_tier(3));
create policy "Applications self or HR read" on public.applications for select using (user_id=auth.uid() or public.current_user_has_tier(2));
create policy "Audit log tier four read" on public.audit_logs for select using (public.current_user_has_tier(4));
create policy "Payout receipts self or managers read" on public.payout_receipts for select using (user_id=auth.uid() or public.current_user_has_tier(3));
create policy "Jet requests self or hosts read" on public.private_jet_requests for select using (user_id=auth.uid() or public.current_user_has_tier(1));
create policy "Aircraft licenses visible to employee or managers" on public.aircraft_licenses for select using (user_id=auth.uid() or public.current_user_has_tier(3));
revoke all on public.role_sync_queue, public.flight_sync_queue, public.flight_event_cleanup_queue,
  public.bot_heartbeats, public.flycorex_migration_archive, public.bot_economy_cooldowns from anon, authenticated;
grant all on public.role_sync_queue, public.bot_economy_cooldowns to service_role;
grant select on public.vip_memberships to service_role;
grant all on public.flight_sync_queue to service_role;
grant all on public.flight_event_cleanup_queue to service_role;
grant usage, select on sequence public.flight_event_cleanup_queue_id_seq to service_role;
grant select, insert, update on public.bot_heartbeats to service_role;
grant all on public.flycorex_migration_archive to service_role;
grant select on public.users, public.user_roles, public.ranks, public.app_roles, public.system_settings to service_role;
grant select, insert, update on public.flights, public.bookings to service_role;
grant usage, select on sequence public.flight_sync_queue_id_seq to service_role;

grant select on public.ranks, public.app_roles, public.system_settings, public.flights to anon, authenticated;
grant select on public.users, public.user_roles, public.ticket_inventory, public.class_unlocks, public.bookings,
  public.clock_sessions, public.applications, public.payout_receipts, public.private_jet_requests, public.aircraft_licenses,
  public.vip_memberships, public.flight_assignments,public.flight_menu_orders,
  public.passenger_miles_balances,public.passenger_miles_ledger,public.passenger_badges to authenticated;
revoke insert,update,delete on public.flight_menu_orders from anon,authenticated;
revoke insert,update,delete on public.passenger_miles_balances,public.passenger_miles_ledger,public.passenger_badges from anon,authenticated;
revoke all on public.flight_wallet_rewards from anon, authenticated;
grant select on public.flight_wallet_rewards to authenticated;
grant select on public.audit_logs to authenticated;
revoke all on function public.purchase_store_item_for_user(uuid,text,text) from public, anon, authenticated, service_role;
revoke execute on function public.bot_sync_discord_member(text,text[],text,text[]),
  public.bot_claim_reward(text,text), public.bot_transfer_wallet(text,text,bigint),
  public.bot_purchase_store_item(text,text,text), public.bot_claim_vip_reward(text),
  public.bot_reconcile_expired_ticket_roles(), public.bot_reconcile_expired_vip_roles(),
  public.claim_vip_reward_for_user(uuid)
  from public, anon, authenticated;
grant execute on function public.bot_sync_discord_member(text,text[],text,text[]),
  public.bot_claim_reward(text,text), public.bot_transfer_wallet(text,text,bigint),
  public.bot_purchase_store_item(text,text,text), public.bot_claim_vip_reward(text),
  public.bot_reconcile_expired_ticket_roles(), public.bot_reconcile_expired_vip_roles() to service_role;
revoke execute on function public.submit_application(text,jsonb), public.book_flight(uuid,text),
  public.place_flight_menu_order(uuid,jsonb,text),
  public.purchase_store_item(text,text), public.claim_vip_reward(), public.claim_executive_weekly_ticket(text),
  public.cancel_booking(uuid), public.refund_unused_ticket(uuid), public.cancel_my_jet_request(uuid),
  public.get_jet_request_queue(), public.cancel_jet_request(uuid,text), public.clock_in(uuid), public.clock_out(),
  public.review_application(uuid,text,text), public.cancel_flight(uuid,text),
  public.mark_paid(uuid,text), public.set_user_pay_rate(uuid,numeric,text),
  public.adjust_wallet_balance(uuid,bigint,text),
  public.set_passenger_boarded(uuid,boolean), public.purchase_miles_shop_item(text),
  public.sync_discord_roles(), public.sync_user_roles(uuid), public.create_flight(jsonb),
  public.set_flight_status(uuid,text,text), public.set_flight_host_info(uuid,text,text), public.set_application_open(text,boolean,text),
  public.set_system_setting(text,jsonb,text), public.set_passenger_miles_setting(text,jsonb,text),
  public.manage_employee(uuid,text,text,text),
  public.set_member_staff_tier(uuid,smallint,text),
  public.adjust_clock_session(uuid,timestamptz,timestamptz,text), public.claim_jet_request(uuid,text),
  public.request_private_jet(uuid), public.get_open_shift_review(), public.get_staff_directory(),public.get_my_effective_robux_rate(),
  public.get_assigned_flight_manifest(),
  public.current_user_is_portal_owner(), public.get_owner_preview_members(), public.get_owner_member_preview(uuid),
  public.get_licensed_pilots(text),public.get_flight_crew_candidates(text),public.set_flight_assignments(uuid,jsonb,text),
  public.search_audit_logs(text,integer,integer)
  from public, anon, authenticated;
revoke all on function public.queue_flight_wallet_rewards() from public, anon, authenticated;
revoke all on function public.award_passenger_miles_on_flight_end() from public, anon, authenticated;
revoke execute on function public.approve_flight_wallet_rewards(uuid,text) from public, anon, authenticated;
grant execute on function public.submit_application(text,jsonb), public.book_flight(uuid,text),
  public.place_flight_menu_order(uuid,jsonb,text),
  public.purchase_store_item(text,text), public.claim_vip_reward(), public.claim_executive_weekly_ticket(text),
  public.cancel_booking(uuid), public.refund_unused_ticket(uuid), public.cancel_my_jet_request(uuid),
  public.get_jet_request_queue(), public.cancel_jet_request(uuid,text), public.clock_in(uuid), public.clock_out(),
  public.review_application(uuid,text,text), public.cancel_flight(uuid,text),
  public.mark_paid(uuid,text), public.set_user_pay_rate(uuid,numeric,text),
  public.adjust_wallet_balance(uuid,bigint,text),
  public.sync_discord_roles(), public.sync_user_roles(uuid), public.create_flight(jsonb),
  public.set_flight_status(uuid,text,text), public.set_flight_host_info(uuid,text,text), public.set_application_open(text,boolean,text),
  public.set_system_setting(text,jsonb,text), public.set_passenger_miles_setting(text,jsonb,text),
  public.manage_employee(uuid,text,text,text),
  public.set_member_staff_tier(uuid,smallint,text),
  public.adjust_clock_session(uuid,timestamptz,timestamptz,text), public.claim_jet_request(uuid,text),
  public.request_private_jet(uuid), public.get_open_shift_review(), public.get_staff_directory(),public.get_my_effective_robux_rate(),
  public.set_passenger_boarded(uuid,boolean), public.purchase_miles_shop_item(text),
  public.current_user_is_portal_owner(), public.get_owner_preview_members(), public.get_owner_member_preview(uuid),
  public.get_assigned_flight_manifest(),
  public.get_licensed_pilots(text),public.get_flight_crew_candidates(text),public.set_flight_assignments(uuid,jsonb,text),
  public.search_audit_logs(text,integer,integer)
  to authenticated;
grant execute on function public.approve_flight_wallet_rewards(uuid,text) to authenticated;
revoke execute on function public.refresh_flight_crew_roster(uuid), public.replace_flight_crew(uuid,jsonb,text)
  from public, anon, authenticated;
revoke execute on function public.get_bot_health() from public, anon;
grant execute on function public.get_bot_health() to authenticated;
revoke execute on function public.current_user_has_tier(integer), public.current_user_is_employee() from public, anon, authenticated;
grant execute on function public.current_user_has_tier(integer), public.current_user_is_employee() to authenticated;
revoke execute on function public.public_flight_summary(uuid) from public;
grant execute on function public.public_flight_summary(uuid) to anon, authenticated;
revoke execute on function public.effective_robux_rate(uuid) from public, anon, authenticated;
revoke all on public.open_shift_review from public, anon, authenticated;

do $$
begin
  if exists(select 1 from pg_publication where pubname='supabase_realtime')
     and not exists(select 1 from pg_publication_tables where pubname='supabase_realtime' and schemaname='public' and tablename='role_sync_queue') then
    alter publication supabase_realtime add table public.role_sync_queue;
  end if;
end $$;


-- Owner data management, confirmation challenges, and delete restrictions.
create schema if not exists private;
revoke all on schema private from public, anon, authenticated, service_role;

create table private.owner_deletion_audit (
  id bigint generated always as identity primary key,
  deleted_at timestamptz not null default now(),
  actor_user_id uuid not null,
  record_type text not null,
  record_key jsonb not null check (jsonb_typeof(record_key) = 'object'),
  label text not null,
  reason text not null check (length(reason) between 1 and 300)
);

create table private.owner_delete_challenges (
  challenge_id uuid primary key default gen_random_uuid(),
  owner_user_id uuid not null references public.users(id) on delete cascade,
  created_at timestamptz not null default now(),
  expires_at timestamptz not null,
  consumed_at timestamptz
);
create index owner_delete_challenges_expiry_idx
  on private.owner_delete_challenges(expires_at);

create table private.owner_delete_password_limits (
  owner_user_id uuid primary key,
  window_started_at timestamptz not null,
  failed_attempts integer not null default 0 check (failed_attempts >= 0),
  in_flight integer not null default 0 check (in_flight >= 0)
);

create or replace function public.enqueue_booking_flight_sync()
returns trigger language plpgsql set search_path = public
as $$
begin
  if tg_op = 'DELETE' then
    if coalesce(current_setting('app.owner_delete_flight_cleanup',true),'')='true' then
      return old;
    end if;
    insert into public.flight_sync_queue(flight_id) values(old.flight_id);
    return old;
  end if;
  insert into public.flight_sync_queue(flight_id) values(new.flight_id);
  return new;
end;
$$;

create or replace function public.enqueue_inventory_role_sync()
returns trigger language plpgsql security definer set search_path = public
as $$
declare old_key text; new_key text;
begin
  if coalesce(current_setting('app.owner_delete_member_cleanup',true),'')='true' then
    if tg_op='DELETE' then return old; end if;
    return new;
  end if;
  if tg_op <> 'INSERT' then
    old_key := case when old.ticket_kind='class' then 'ticket:' else 'charter:' end || old.ticket_name;
    insert into public.role_sync_queue(user_id,role_key,action) values(old.user_id,old_key,'sync');
  end if;
  if tg_op <> 'DELETE' then
    new_key := case when new.ticket_kind='class' then 'ticket:' else 'charter:' end || new.ticket_name;
    if tg_op='INSERT' then
      insert into public.role_sync_queue(user_id,role_key,action) values(new.user_id,new_key,'sync');
    elsif new.user_id is distinct from old.user_id or new_key is distinct from old_key then
      insert into public.role_sync_queue(user_id,role_key,action) values(new.user_id,new_key,'sync');
    end if;
  end if;
  if tg_op='DELETE' then return old; end if;
  return new;
end;
$$;

create or replace function public.enqueue_class_unlock_role_sync()
returns trigger language plpgsql security definer set search_path = public
as $$
begin
  if coalesce(current_setting('app.owner_delete_member_cleanup',true),'')='true' then
    if tg_op='DELETE' then return old; end if;
    return new;
  end if;
  insert into public.role_sync_queue(user_id,role_key,action)
  values (case when tg_op='DELETE' then old.user_id else new.user_id end,
          'class:' || case when tg_op='DELETE' then old.class_name else new.class_name end,'sync');
  if tg_op='DELETE' then return old; end if;
  return new;
end;
$$;

create or replace function public.enqueue_flight_booked_role_sync()
returns trigger language plpgsql security definer set search_path = public
as $$
begin
  if coalesce(current_setting('app.owner_delete_member_cleanup',true),'')='true' then
    if tg_op='DELETE' then return old; end if;
    return new;
  end if;
  if tg_op <> 'INSERT' then
    insert into public.role_sync_queue(user_id,role_key,action) values(old.user_id,'flight_booked','sync');
  end if;
  if tg_op='INSERT' then
    insert into public.role_sync_queue(user_id,role_key,action) values(new.user_id,'flight_booked','sync');
  elsif tg_op='UPDATE' and new.user_id is distinct from old.user_id then
    insert into public.role_sync_queue(user_id,role_key,action) values(new.user_id,'flight_booked','sync');
  end if;
  if tg_op='DELETE' then return old; end if;
  return new;
end;
$$;

create or replace function public.enqueue_vip_role_sync()
returns trigger language plpgsql security definer set search_path = public
as $$
declare target_user uuid; target_tier text;
begin
  if tg_op='DELETE' then
    target_user := old.user_id;
    target_tier := old.membership_tier;
  else
    target_user := new.user_id;
    target_tier := new.membership_tier;
  end if;
  if coalesce(current_setting('app.owner_delete_member_cleanup',true),'')<>'true' then
    insert into public.role_sync_queue(user_id,role_key,action)
    values(target_user,case target_tier when 'executive_club' then 'executive_club' else 'vip' end,'sync');
  end if;
  if tg_op='DELETE' then return old; end if;
  return new;
end;
$$;
drop trigger if exists vip_memberships_queue_role_sync_delete on public.vip_memberships;
create trigger vip_memberships_queue_role_sync_delete after delete on public.vip_memberships
for each row execute function public.enqueue_vip_role_sync();

revoke all on private.owner_deletion_audit, private.owner_delete_challenges,
  private.owner_delete_password_limits from public, anon, authenticated, service_role;

create or replace function private.prevent_owner_deletion_audit_mutation()
returns trigger language plpgsql set search_path = pg_catalog
as $$
begin
  raise exception 'Owner deletion history is append-only';
end;
$$;
create trigger owner_deletion_audit_no_mutation
  before update or delete or truncate on private.owner_deletion_audit
  for each statement execute function private.prevent_owner_deletion_audit_mutation();

create or replace function public.owner_delete_start_password_attempt(p_owner_id uuid)
returns boolean language plpgsql security definer set search_path = public, private, pg_temp
as $$
declare limits private.owner_delete_password_limits%rowtype;
begin
  if coalesce(auth.jwt()->>'role','') <> 'service_role' then
    raise exception 'Service role required';
  end if;
  if p_owner_id is null then raise exception 'Owner id is required'; end if;

  insert into private.owner_delete_password_limits(owner_user_id,window_started_at)
  values(p_owner_id,clock_timestamp()) on conflict(owner_user_id) do nothing;
  select * into limits from private.owner_delete_password_limits
    where owner_user_id=p_owner_id for update;
  if clock_timestamp() >= limits.window_started_at + interval '15 minutes' then
    update private.owner_delete_password_limits
      set window_started_at=clock_timestamp(),failed_attempts=0,in_flight=0
      where owner_user_id=p_owner_id
      returning * into limits;
  end if;
  if limits.failed_attempts >= 5 or limits.failed_attempts + limits.in_flight >= 5 then
    return false;
  end if;
  update private.owner_delete_password_limits
    set in_flight=in_flight+1 where owner_user_id=p_owner_id;
  return true;
end;
$$;

create or replace function public.owner_delete_finish_password_attempt(p_owner_id uuid,p_succeeded boolean)
returns void language plpgsql security definer set search_path = public, private, pg_temp
as $$
declare limits private.owner_delete_password_limits%rowtype;
begin
  if coalesce(auth.jwt()->>'role','') <> 'service_role' then
    raise exception 'Service role required';
  end if;
  select * into limits from private.owner_delete_password_limits
    where owner_user_id=p_owner_id for update;
  if not found or limits.in_flight < 1 then raise exception 'No password attempt is in progress'; end if;
  update private.owner_delete_password_limits
    set in_flight=in_flight-1,
        failed_attempts=failed_attempts + case when p_succeeded then 0 else 1 end
    where owner_user_id=p_owner_id;
end;
$$;

create or replace function public.owner_delete_issue_challenge(p_owner_id uuid)
returns uuid language plpgsql security definer set search_path = public, private, pg_temp
as $$
declare issued uuid;
begin
  if coalesce(auth.jwt()->>'role','') <> 'service_role' then
    raise exception 'Service role required';
  end if;
  if p_owner_id is null then raise exception 'Owner id is required'; end if;
  delete from private.owner_delete_challenges
    where expires_at <= clock_timestamp() or consumed_at is not null;
  insert into private.owner_delete_challenges(owner_user_id,expires_at)
    values(p_owner_id,clock_timestamp()+interval '2 minutes')
    returning challenge_id into issued;
  return issued;
end;
$$;

create or replace function public.get_owner_deletable_records(
  category text, search_text text, page_limit integer, page_offset integer
)
returns table(record_type text,record_key jsonb,label text,details text,occurred_at timestamptz)
language plpgsql stable security definer set search_path = public, private, pg_temp
as $$
begin
  if auth.uid() is null or not public.current_user_is_portal_owner() then
    raise exception 'Portal owner access required';
  end if;
  if category not in ('flights','audit_logs','members','employee','ranks','system_settings') then
    raise exception 'Unknown deletion category';
  end if;
  if page_limit is null or page_limit < 1 or page_limit > 100
     or page_offset is null or page_offset < 0 or page_offset > 100000 then
    raise exception 'Page limit must be 1-100 and offset must be 0-100000';
  end if;

  return query
  with candidates as (
    select 'flights'::text as category,'flight'::text as record_type,
      jsonb_build_object('id',f.id::text) as record_key,
      f.flight_number||' — '||f.origin||' to '||f.destination as label,
      concat_ws(' · ',f.status,to_char(f.departure_at at time zone 'UTC','YYYY-MM-DD HH24:MI UTC'),
        (select count(*)::text||' bookings' from public.bookings b where b.flight_id=f.id),
        (select count(*)::text||' crew assignments' from public.flight_assignments a where a.flight_id=f.id),
        (select count(*)::text||' menu orders' from public.flight_menu_orders m where m.flight_id=f.id),
        (select count(*)::text||' wallet rewards' from public.flight_wallet_rewards r where r.flight_id=f.id),
        (select count(*)::text||' BA Miles awards' from public.passenger_miles_ledger l
          join public.bookings b on b.id=l.source_booking_id
          where b.flight_id=f.id and l.event_kind='flight_award')) as details,
      f.departure_at as occurred_at
    from public.flights f
    union all
    select 'audit_logs','audit_log',jsonb_build_object('id',l.id::text),
      l.target_type||coalesce(' · '||l.target_id,''),
      concat_ws(' · ',l.field_changed,l.reason_note),l.occurred_at
    from public.audit_logs l
    union all
    select 'members','member_profile',jsonb_build_object('id',u.id::text),
      coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member'),
      concat_ws(' · ','Auth account remains; profile and linked portal data will be removed','Wallet '||u.wallet_balance::text,
        'Robux owed '||u.robux_owed::text),u.created_at
    from public.users u
    where u.id <> auth.uid()
    union all
    select 'members','miles_balance',jsonb_build_object('user_id',b.user_id::text),
      coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · BA Miles balance',
      'Balance '||b.balance::text,b.updated_at
    from public.passenger_miles_balances b join public.users u on u.id=b.user_id
    where u.id <> auth.uid()
    union all
    select 'members','miles_ledger',jsonb_build_object('id',l.id::text),
      coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · BA Miles ledger',
      concat_ws(' · ',l.event_kind,'Delta '||l.miles_delta::text,l.details),l.created_at
    from public.passenger_miles_ledger l join public.users u on u.id=l.user_id
    where u.id <> auth.uid()
    union all
    select 'members','passenger_badge',jsonb_build_object('user_id',b.user_id::text,'badge_key',b.badge_key),
      coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · Badge '||b.badge_key,
      b.source,b.earned_at
    from public.passenger_badges b join public.users u on u.id=b.user_id
    where u.id <> auth.uid()
    union all
    select 'members','ticket_inventory',jsonb_build_object('id',t.id::text),
      coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · '||t.ticket_name,
      concat_ws(' · ',t.ticket_kind,'Purchased '||to_char(t.purchased_at at time zone 'UTC','YYYY-MM-DD HH24:MI UTC')),t.purchased_at
    from public.ticket_inventory t join public.users u on u.id=t.user_id
    where u.id <> auth.uid()
    union all
    select 'members','class_unlock',jsonb_build_object('user_id',c.user_id::text,'class_name',c.class_name),
      coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · Class '||c.class_name,
      'Class unlock',c.unlocked_at
    from public.class_unlocks c join public.users u on u.id=c.user_id
    where u.id <> auth.uid()
    union all
    select 'members','vip_membership',jsonb_build_object('id',m.id::text),
      coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · '||m.membership_tier,
      concat_ws(' · ','Expires '||to_char(m.expires_at at time zone 'UTC','YYYY-MM-DD HH24:MI UTC'),'Total earned '||m.total_earned::text),m.purchased_at
    from public.vip_memberships m join public.users u on u.id=m.user_id
    where u.id <> auth.uid()
    union all
    select 'members','private_jet_request',jsonb_build_object('id',r.id::text),
      coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · '||r.jet_name,
      r.status,r.requested_at
    from public.private_jet_requests r join public.users u on u.id=r.user_id
    where u.id <> auth.uid()
    union all
    select 'employee','application',jsonb_build_object('id',a.id::text),
      coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · '||a.application_role,
      a.status,a.submitted_at
    from public.applications a join public.users u on u.id=a.user_id
    union all
    select 'employee','shift',jsonb_build_object('id',s.id::text),
      coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · Employee shift',
      concat_ws(' · ',to_char(s.clocked_in_at at time zone 'UTC','YYYY-MM-DD HH24:MI UTC'),
        coalesce(s.minutes_worked::text||' minutes','Open shift')),s.clocked_in_at
    from public.clock_sessions s join public.users u on u.id=s.user_id
    union all
    select 'employee','aircraft_license',jsonb_build_object('id',l.id::text),
      coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · License '||l.aircraft,
      'Granted '||to_char(l.granted_at at time zone 'UTC','YYYY-MM-DD HH24:MI UTC'),l.granted_at
    from public.aircraft_licenses l join public.users u on u.id=l.user_id
    union all
    select 'employee','payout_receipt',jsonb_build_object('id',p.id::text),
      coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · Payout receipt',
      concat_ws(' · ','Amount '||p.amount::text,p.note),p.paid_at
    from public.payout_receipts p join public.users u on u.id=p.user_id
    union all
    select 'ranks','rank',jsonb_build_object('id',r.id::text),r.display_name,
      concat_ws(' · ',r.rank_key,r.department_key,'Rate '||r.hourly_robux_rate::text),r.created_at
    from public.ranks r
    union all
    select 'system_settings','system_setting',jsonb_build_object('setting_key',s.setting_key),
      s.setting_key,s.description,s.updated_at
    from public.system_settings s
    where s.setting_key in (
      'base_robux_rate','rank_rates','reapply_cooldown_days','shift_safety_cap_hours',
      'class_unlock_prices','ticket_prices','ticket_expiry_days','charter_tickets',
      'charter_expiry_days','membership_tiers','inflight_menu','passenger_miles_per_flight',
      'passenger_miles_badges','passenger_miles_shop','vip_membership',
      'application_open_Pilot','application_open_Air Traffic Control (ATC)',
      'application_open_Ground Operations','application_open_Flight Attendant',
      'application_open_Escort Pilot','application_open_Coast Guard',
      'application_open_Boarding Agent'
    )
  )
  select c.record_type,c.record_key,c.label,c.details,c.occurred_at
  from candidates c
  where c.category=$1
    and (nullif(trim($2),'') is null
      or concat_ws(' ',c.record_type,c.record_key::text,c.label,c.details) ilike '%'||trim($2)||'%')
  order by c.occurred_at desc nulls last,c.record_type,c.record_key::text
  limit $3 offset $4;
end;
$$;

create or replace function public.get_owner_deletion_history(page_limit integer,page_offset integer)
returns table(id bigint,deleted_at timestamptz,record_type text,record_key jsonb,label text,reason text)
language plpgsql stable security definer set search_path = public, private, pg_temp
as $$
begin
  if auth.uid() is null or not public.current_user_is_portal_owner() then
    raise exception 'Portal owner access required';
  end if;
  if page_limit is null or page_limit < 1 or page_limit > 100
     or page_offset is null or page_offset < 0 or page_offset > 100000 then
    raise exception 'Page limit must be 1-100 and offset must be 0-100000';
  end if;
  return query
    select a.id,a.deleted_at,a.record_type,a.record_key,a.label,a.reason
    from private.owner_deletion_audit a
    order by a.deleted_at desc,a.id desc
    limit $1 offset $2;
end;
$$;

create or replace function public.owner_delete_record(
  record_type text,record_key jsonb,reason text,challenge_id uuid
)
returns jsonb language plpgsql security definer set search_path = public, private, pg_temp
as $$
declare
  clean_reason text := nullif(trim(reason),'');
  target_uuid uuid;
  target_bigint bigint;
  target_user uuid;
  target_text text;
  old_record record;
  deleted_label text;
  earned record;
begin
  if auth.uid() is null or not public.current_user_is_portal_owner() then
    raise exception 'Portal owner access required';
  end if;
  if clean_reason is null or length(clean_reason)>300 then
    raise exception 'A reason of 1-300 characters is required';
  end if;
  if challenge_id is null or record_key is null or jsonb_typeof(record_key) is distinct from 'object' then
    raise exception 'A valid one-use challenge and record key are required';
  end if;
  perform 1 from private.owner_delete_challenges c
    where c.challenge_id=owner_delete_record.challenge_id
      and c.owner_user_id=auth.uid() and c.consumed_at is null
      and c.expires_at>clock_timestamp()
    for update;
  if not found then raise exception 'Password challenge is invalid, expired, or already used'; end if;
  update private.owner_delete_challenges set consumed_at=clock_timestamp()
    where private.owner_delete_challenges.challenge_id=owner_delete_record.challenge_id;

  perform set_config('app.reason',clean_reason,true);

  if record_type='flight' then
    if record_key - 'id' <> '{}'::jsonb or nullif(record_key->>'id','') is null then
      raise exception 'Flight record key must contain only id';
    end if;
    begin target_uuid := (record_key->>'id')::uuid;
    exception when invalid_text_representation then raise exception 'Flight id must be a UUID'; end;
    select f.flight_number||' — '||f.origin||' to '||f.destination into deleted_label
      from public.flights f where f.id=target_uuid for update;
    if not found then raise exception 'Flight not found'; end if;

    delete from public.flight_wallet_rewards where flight_id=target_uuid;
    for earned in
      select l.user_id,sum(l.miles_delta)::bigint as miles
      from public.passenger_miles_ledger l
      join public.bookings b on b.id=l.source_booking_id
      where b.flight_id=target_uuid and l.event_kind='flight_award'
      group by l.user_id
    loop
      update public.passenger_miles_balances
        set balance=greatest(0,balance-earned.miles),updated_at=now()
        where user_id=earned.user_id;
    end loop;
    delete from public.passenger_miles_ledger l using public.bookings b
      where l.source_booking_id=b.id and b.flight_id=target_uuid and l.event_kind='flight_award';
    delete from public.flight_menu_orders where flight_id=target_uuid;
    update public.ticket_inventory ti
      set used_at=null,booking_id=null,
          expires_at=now()+make_interval(days=>coalesce((
            select (s.setting_value #>> '{}')::integer
            from public.system_settings s where s.setting_key='ticket_expiry_days'
          ),7))
      from public.bookings b
      where b.flight_id=target_uuid and b.status='Booked' and b.ticket_id=ti.id;
    perform set_config('app.owner_delete_flight_cleanup','true',true);
    delete from public.bookings where flight_id=target_uuid;
    perform set_config('app.owner_delete_flight_cleanup','false',true);
    delete from public.flight_assignments where flight_id=target_uuid;
    delete from public.flights where id=target_uuid;

  elsif record_type='audit_log' then
    if record_key - 'id' <> '{}'::jsonb or coalesce(record_key->>'id','') !~ '^[0-9]+$' then
      raise exception 'Audit log record key must contain only a decimal id';
    end if;
    begin target_bigint := (record_key->>'id')::bigint;
    exception when numeric_value_out_of_range then raise exception 'Audit log id is out of range'; end;
    select l.target_type||coalesce(' · '||l.target_id,'') into deleted_label
      from public.audit_logs l where l.id=target_bigint for update;
    if not found then raise exception 'Audit log record not found'; end if;
    delete from public.audit_logs where id=target_bigint;

  elsif record_type='member_profile' then
    if record_key - 'id' <> '{}'::jsonb or nullif(record_key->>'id','') is null then
      raise exception 'Member profile record key must contain only id';
    end if;
    begin target_uuid := (record_key->>'id')::uuid;
    exception when invalid_text_representation then raise exception 'Member id must be a UUID'; end;
    if target_uuid=auth.uid() then raise exception 'You cannot delete the portal owner profile'; end if;
    select coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')
      into deleted_label from public.users u where u.id=target_uuid for update;
    if not found then raise exception 'Member profile not found'; end if;
    delete from public.payout_receipts where user_id=target_uuid;
    update public.payout_receipts set paid_by=null where paid_by=target_uuid;
    delete from public.flight_wallet_rewards where user_id=target_uuid;
    update public.flight_wallet_rewards set approved_by=null where approved_by=target_uuid;
    delete from public.bot_economy_cooldowns
      where discord_user_id=(select u.discord_user_id from public.users u where u.id=target_uuid);
    perform set_config('app.owner_delete_member_cleanup','true',true);
    perform set_config('app.role_sync_source','discord_bot',true);
    delete from public.users where id=target_uuid;

  elsif record_type='miles_balance' then
    if record_key - 'user_id' <> '{}'::jsonb or nullif(record_key->>'user_id','') is null then
      raise exception 'Miles balance key must contain only user_id';
    end if;
    begin target_user := (record_key->>'user_id')::uuid;
    exception when invalid_text_representation then raise exception 'Member id must be a UUID'; end;
    if target_user=auth.uid() then raise exception 'Owner economy records cannot be deleted'; end if;
    select coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · BA Miles balance'
      into deleted_label from public.passenger_miles_balances b join public.users u on u.id=b.user_id
      where b.user_id=target_user for update of b;
    if not found then raise exception 'Miles balance not found'; end if;
    delete from public.passenger_miles_balances where user_id=target_user;

  elsif record_type='miles_ledger' then
    if record_key - 'id' <> '{}'::jsonb or coalesce(record_key->>'id','') !~ '^[0-9]+$' then
      raise exception 'Miles ledger key must contain only a decimal id';
    end if;
    begin target_bigint := (record_key->>'id')::bigint;
    exception when numeric_value_out_of_range then raise exception 'Miles ledger id is out of range'; end;
    select coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · BA Miles ledger'
      into deleted_label from public.passenger_miles_ledger l join public.users u on u.id=l.user_id
      where l.id=target_bigint and l.user_id<>auth.uid() for update of l;
    if not found then raise exception 'Miles ledger record not found'; end if;
    delete from public.passenger_miles_ledger where id=target_bigint;

  elsif record_type='passenger_badge' then
    if record_key - 'user_id' - 'badge_key' <> '{}'::jsonb
       or nullif(record_key->>'user_id','') is null or nullif(record_key->>'badge_key','') is null then
      raise exception 'Badge key must contain only user_id and badge_key';
    end if;
    begin target_user := (record_key->>'user_id')::uuid;
    exception when invalid_text_representation then raise exception 'Member id must be a UUID'; end;
    if target_user=auth.uid() then raise exception 'Owner economy records cannot be deleted'; end if;
    target_text := record_key->>'badge_key';
    select coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · Badge '||b.badge_key
      into deleted_label from public.passenger_badges b join public.users u on u.id=b.user_id
      where b.user_id=target_user and b.badge_key=target_text for update of b;
    if not found then raise exception 'Passenger badge not found'; end if;
    delete from public.passenger_badges where user_id=target_user and badge_key=target_text;

  elsif record_type='ticket_inventory' then
    if record_key - 'id' <> '{}'::jsonb or nullif(record_key->>'id','') is null then
      raise exception 'Ticket record key must contain only id';
    end if;
    begin target_uuid := (record_key->>'id')::uuid;
    exception when invalid_text_representation then raise exception 'Ticket id must be a UUID'; end;
    select coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · '||t.ticket_name
      into deleted_label from public.ticket_inventory t join public.users u on u.id=t.user_id
      where t.id=target_uuid and t.user_id<>auth.uid() for update of t;
    if not found then raise exception 'Ticket record not found'; end if;
    delete from public.ticket_inventory where id=target_uuid;

  elsif record_type='class_unlock' then
    if record_key - 'user_id' - 'class_name' <> '{}'::jsonb
       or nullif(record_key->>'user_id','') is null or nullif(record_key->>'class_name','') is null then
      raise exception 'Class unlock key must contain only user_id and class_name';
    end if;
    begin target_user := (record_key->>'user_id')::uuid;
    exception when invalid_text_representation then raise exception 'Member id must be a UUID'; end;
    if target_user=auth.uid() then raise exception 'Owner economy records cannot be deleted'; end if;
    target_text := record_key->>'class_name';
    select coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · Class '||c.class_name
      into deleted_label from public.class_unlocks c join public.users u on u.id=c.user_id
      where c.user_id=target_user and c.class_name=target_text for update of c;
    if not found then raise exception 'Class unlock not found'; end if;
    delete from public.class_unlocks where user_id=target_user and class_name=target_text;

  elsif record_type='vip_membership' then
    if record_key - 'id' <> '{}'::jsonb or nullif(record_key->>'id','') is null then
      raise exception 'Membership record key must contain only id';
    end if;
    begin target_uuid := (record_key->>'id')::uuid;
    exception when invalid_text_representation then raise exception 'Membership id must be a UUID'; end;
    select coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · '||m.membership_tier
      into deleted_label from public.vip_memberships m join public.users u on u.id=m.user_id
      where m.id=target_uuid and m.user_id<>auth.uid() for update of m;
    if not found then raise exception 'Membership record not found'; end if;
    delete from public.vip_memberships where id=target_uuid;

  elsif record_type='private_jet_request' then
    if record_key - 'id' <> '{}'::jsonb or nullif(record_key->>'id','') is null then
      raise exception 'Jet request key must contain only id';
    end if;
    begin target_uuid := (record_key->>'id')::uuid;
    exception when invalid_text_representation then raise exception 'Jet request id must be a UUID'; end;
    select coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · '||r.jet_name
      into deleted_label from public.private_jet_requests r join public.users u on u.id=r.user_id
      where r.id=target_uuid and r.user_id<>auth.uid() for update of r;
    if not found then raise exception 'Jet request not found'; end if;
    delete from public.private_jet_requests where id=target_uuid;

  elsif record_type='application' then
    if record_key - 'id' <> '{}'::jsonb or nullif(record_key->>'id','') is null then
      raise exception 'Application key must contain only id';
    end if;
    begin target_uuid := (record_key->>'id')::uuid;
    exception when invalid_text_representation then raise exception 'Application id must be a UUID'; end;
    select coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · '||a.application_role
      into deleted_label from public.applications a join public.users u on u.id=a.user_id
      where a.id=target_uuid for update of a;
    if not found then raise exception 'Application not found'; end if;
    delete from public.applications where id=target_uuid;

  elsif record_type='shift' then
    if record_key - 'id' <> '{}'::jsonb or nullif(record_key->>'id','') is null then
      raise exception 'Shift key must contain only id';
    end if;
    begin target_uuid := (record_key->>'id')::uuid;
    exception when invalid_text_representation then raise exception 'Shift id must be a UUID'; end;
    select coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · Employee shift'
      into deleted_label from public.clock_sessions s join public.users u on u.id=s.user_id
      where s.id=target_uuid for update of s;
    if not found then raise exception 'Shift not found'; end if;
    delete from public.clock_sessions where id=target_uuid;

  elsif record_type='aircraft_license' then
    if record_key - 'id' <> '{}'::jsonb or nullif(record_key->>'id','') is null then
      raise exception 'License key must contain only id';
    end if;
    begin target_uuid := (record_key->>'id')::uuid;
    exception when invalid_text_representation then raise exception 'License id must be a UUID'; end;
    select coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · License '||l.aircraft
      into deleted_label from public.aircraft_licenses l join public.users u on u.id=l.user_id
      where l.id=target_uuid for update of l;
    if not found then raise exception 'License not found'; end if;
    delete from public.aircraft_licenses where id=target_uuid;

  elsif record_type='payout_receipt' then
    if record_key - 'id' <> '{}'::jsonb or nullif(record_key->>'id','') is null then
      raise exception 'Payout receipt key must contain only id';
    end if;
    begin target_uuid := (record_key->>'id')::uuid;
    exception when invalid_text_representation then raise exception 'Payout receipt id must be a UUID'; end;
    select coalesce(nullif(trim(u.roblox_username),''),nullif(trim(u.discord_display_name),''),'Member')||' · Payout receipt'
      into deleted_label from public.payout_receipts p join public.users u on u.id=p.user_id
      where p.id=target_uuid for update of p;
    if not found then raise exception 'Payout receipt not found'; end if;
    delete from public.payout_receipts where id=target_uuid;

  elsif record_type='rank' then
    if record_key - 'id' <> '{}'::jsonb or nullif(record_key->>'id','') is null then
      raise exception 'Rank key must contain only id';
    end if;
    begin target_uuid := (record_key->>'id')::uuid;
    exception when invalid_text_representation then raise exception 'Rank id must be a UUID'; end;
    select r.display_name into deleted_label from public.ranks r where r.id=target_uuid for update;
    if not found then raise exception 'Rank not found'; end if;
    if exists(select 1 from public.users u where u.rank_id=target_uuid) then
      raise exception 'Reassign all members from this rank before deleting it';
    end if;
    delete from public.ranks where id=target_uuid;

  elsif record_type='system_setting' then
    if record_key - 'setting_key' <> '{}'::jsonb or nullif(record_key->>'setting_key','') is null then
      raise exception 'Setting key must contain only setting_key';
    end if;
    target_text := record_key->>'setting_key';
    if target_text not in (
      'base_robux_rate','rank_rates','reapply_cooldown_days','shift_safety_cap_hours',
      'class_unlock_prices','ticket_prices','ticket_expiry_days','charter_tickets',
      'charter_expiry_days','membership_tiers','inflight_menu','passenger_miles_per_flight',
      'passenger_miles_badges','passenger_miles_shop','vip_membership',
      'application_open_Pilot','application_open_Air Traffic Control (ATC)',
      'application_open_Ground Operations','application_open_Flight Attendant',
      'application_open_Escort Pilot','application_open_Coast Guard',
      'application_open_Boarding Agent'
    ) then raise exception 'This system setting is protected or not allowlisted'; end if;
    select s.setting_key into deleted_label from public.system_settings s
      where s.setting_key=target_text for update;
    if not found then raise exception 'System setting not found'; end if;
    delete from public.system_settings where setting_key=target_text;

  else
    raise exception 'Record type is not allowlisted';
  end if;

  insert into private.owner_deletion_audit(actor_user_id,record_type,record_key,label,reason)
    values(auth.uid(),record_type,record_key,deleted_label,clean_reason);
  return jsonb_build_object('deleted',true,'record_type',record_type,
    'record_key',record_key,'label',deleted_label);
end;
$$;

drop policy if exists "Tier one manages flights" on public.flights;
create policy "Tier one creates flights" on public.flights
  for insert with check (public.current_user_has_tier(1));
create policy "Tier one updates flights" on public.flights
  for update using (public.current_user_has_tier(1))
  with check (public.current_user_has_tier(1));

drop policy if exists "Tier four manages user roles" on public.user_roles;
create policy "Tier four inserts user roles" on public.user_roles
  for insert with check (public.current_user_has_tier(4));
create policy "Tier four updates user roles" on public.user_roles
  for update using (public.current_user_has_tier(4))
  with check (public.current_user_has_tier(4));

drop policy if exists "Tier four manages settings" on public.system_settings;
create policy "Tier four inserts settings" on public.system_settings
  for insert with check (public.current_user_has_tier(4));
create policy "Tier four updates settings" on public.system_settings
  for update using (public.current_user_has_tier(4))
  with check (public.current_user_has_tier(4));

revoke delete on table
  public.flights,public.flight_assignments,public.flight_wallet_rewards,
  public.bookings,public.flight_menu_orders,public.audit_logs,
  public.users,public.user_roles,public.passenger_miles_balances,
  public.passenger_miles_ledger,public.passenger_badges,public.ticket_inventory,
  public.class_unlocks,public.vip_memberships,public.private_jet_requests,
  public.applications,public.clock_sessions,public.aircraft_licenses,
  public.payout_receipts,public.ranks,public.system_settings
  from public,anon,authenticated,service_role;

revoke all on function public.get_owner_deletable_records(text,text,integer,integer),
  public.get_owner_deletion_history(integer,integer),
  public.owner_delete_record(text,jsonb,text,uuid),
  public.owner_delete_start_password_attempt(uuid),
  public.owner_delete_finish_password_attempt(uuid,boolean),
  public.owner_delete_issue_challenge(uuid)
  from public,anon,authenticated,service_role;
grant execute on function public.get_owner_deletable_records(text,text,integer,integer),
  public.get_owner_deletion_history(integer,integer),public.owner_delete_record(text,jsonb,text,uuid)
  to authenticated;
grant execute on function public.owner_delete_start_password_attempt(uuid),
  public.owner_delete_finish_password_attempt(uuid,boolean),public.owner_delete_issue_challenge(uuid)
  to service_role;

comment on function public.get_owner_deletable_records(text,text,integer,integer) is
  'Owner-only list returning record_type, record_key, label, details, occurred_at. Categories: flights (flight/id); audit_logs (audit_log/id); members (member_profile/id, miles_balance/user_id, miles_ledger/id, passenger_badge/user_id+badge_key, ticket_inventory/id, class_unlock/user_id+class_name, vip_membership/id, private_jet_request/id); employee (application/id, shift/id, aircraft_license/id, payout_receipt/id); ranks (rank/id); system_settings (system_setting/setting_key). IDs are JSON strings. page_limit is 1-100; page_offset is 0-100000.';
comment on function public.get_owner_deletion_history(integer,integer) is
  'Owner-only read-only history returning id, deleted_at, record_type, record_key, label, reason.';
comment on function public.owner_delete_record(text,jsonb,text,uuid) is
  'Owner-only internal deletion RPC arguments: record_type, record_key, reason, challenge_id. Returns JSONB {deleted,record_type,record_key,label}. Requires a short-lived, service-role-issued one-use challenge.';
comment on table private.owner_deletion_audit is
  'Append-only trail of owner deletions; inaccessible to API roles except through the owner history RPC.';
