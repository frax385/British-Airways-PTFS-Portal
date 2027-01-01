alter table public.app_roles add column if not exists membership_role boolean not null default false;
alter table public.vip_memberships
  add column if not exists membership_tier text not null default 'vip_member_status',
  add column if not exists last_weekly_ticket_at timestamptz;
alter table public.ticket_inventory add column if not exists purchase_price bigint
  check (purchase_price is null or purchase_price >= 0);
alter table public.bookings add column if not exists priority_boarding boolean not null default false;
drop policy if exists "Bookings public manifests and self" on public.bookings;
create policy "Bookings public manifests and self" on public.bookings for select
  using (user_id=auth.uid() or public.current_user_is_employee() or public.current_user_has_tier(1));

alter table public.vip_memberships drop constraint if exists vip_memberships_membership_tier_check;
alter table public.vip_memberships add constraint vip_memberships_membership_tier_check
  check (membership_tier in ('frequent_flyer','executive_club','vip_member_status'));

update public.app_roles set employee_role=role_key=any(array[
  'pilot','atc','ground_operations','flight_attendant','escort_pilot',
  'coast_guard','boarding_agent','airport_worker','employee'
]::text[])
where role_key=any(array[
  'pilot','atc','ground_operations','flight_attendant','escort_pilot',
  'coast_guard','boarding_agent','airport_worker','employee',
  'staff','employee_portal_registered','flight_booked','vip','trusted',
  'certified','certified_pilot_trainer','advertised_content_creator',
  'flight_host','hr','employee_manager','full_admin'
]::text[]);
insert into public.app_roles(role_key,display_name,staff_tier,employee_role,membership_role)
values('executive_club','Executive Club',0,false,true)
on conflict(role_key) do update set membership_role=true;
update public.app_roles set membership_role=true,employee_role=false where role_key='vip';

insert into public.system_settings(setting_key,setting_value,description) values
('membership_tiers','{"frequent_flyer":{"price":5000,"duration_days":30,"ticket_discount_percent":15,"charter_discount_percent":0,"class_ticket_expiry_days":10,"charter_ticket_expiry_days":14,"work_daily_bonus_percent":20,"weekly_free_ticket_cooldown_days":7,"reward_amount":0,"reward_interval_hours":0,"reward_cap":0},"executive_club":{"price":25000,"duration_days":30,"ticket_discount_percent":25,"charter_discount_percent":10,"class_ticket_expiry_days":7,"charter_ticket_expiry_days":14,"work_daily_bonus_percent":0,"weekly_free_ticket_cooldown_days":7,"reward_amount":0,"reward_interval_hours":0,"reward_cap":0},"vip_member_status":{"price":100000,"duration_days":30,"ticket_discount_percent":35,"charter_discount_percent":20,"class_ticket_expiry_days":7,"charter_ticket_expiry_days":21,"work_daily_bonus_percent":0,"weekly_free_ticket_cooldown_days":0,"reward_amount":1000,"reward_interval_hours":4,"reward_cap":300000}}'::jsonb,
'Membership prices, duration, discounts, expiry extensions, payout and weekly ticket limits')
on conflict(setting_key) do nothing;
update public.system_settings
set setting_value=jsonb_set(coalesce(setting_value,'{}'::jsonb),'{Luxury A350}','50000'::jsonb,true)
where setting_key='charter_tickets';
update public.system_settings set setting_value=
  '{"price":100000,"duration_days":30,"reward_amount":1000,"reward_interval_hours":4,"reward_cap":300000}'::jsonb
where setting_key='vip_membership';

create or replace function public.enqueue_vip_role_sync()
returns trigger language plpgsql security definer set search_path=public
as $$
begin
  insert into public.role_sync_queue(user_id,role_key,action)
  values(new.user_id,case new.membership_tier when 'executive_club' then 'executive_club' else 'vip' end,'sync');
  return new;
end;
$$;
drop trigger if exists vip_memberships_queue_role_sync on public.vip_memberships;
create trigger vip_memberships_queue_role_sync after insert or update of expires_at,membership_tier
on public.vip_memberships for each row execute function public.enqueue_vip_role_sync();
drop trigger if exists audit_memberships on public.vip_memberships;
create trigger audit_memberships after insert or update or delete on public.vip_memberships
for each row execute function public.write_audit_row();

create or replace function public.ensure_user_profile()
returns trigger language plpgsql security definer set search_path=public
as $$
begin
  insert into public.users(id,discord_user_id,discord_display_name,discord_avatar_url,wallet_balance)
  values(new.id,new.raw_user_meta_data->>'provider_id',
    coalesce(new.raw_user_meta_data->>'full_name',new.raw_user_meta_data->>'name'),
    new.raw_user_meta_data->>'avatar_url',1000)
  on conflict(id) do update set
    discord_user_id=coalesce(excluded.discord_user_id,public.users.discord_user_id),
    discord_display_name=coalesce(excluded.discord_display_name,public.users.discord_display_name),
    discord_avatar_url=coalesce(excluded.discord_avatar_url,public.users.discord_avatar_url);
  insert into public.user_roles(user_id,role_id,source)
  select new.id,id,'admin' from public.app_roles where role_key='employee_portal_registered'
  on conflict(user_id,role_id) do nothing;
  return new;
end;
$$;

create or replace function public.queue_role_sync()
returns trigger language plpgsql security definer set search_path=public
as $$
declare role_name text; employee_role boolean;
begin
  if coalesce(current_setting('app.role_sync_source',true),'')='discord_bot' then
    if tg_op='DELETE' then return old; end if;
    return new;
  end if;
  if tg_op='INSERT' then
    select ar.role_key,ar.employee_role into role_name,employee_role
      from public.app_roles ar where ar.id=new.role_id;
    if not coalesce(employee_role,false) then return new; end if;
    insert into public.role_sync_queue(user_id,role_key,action) values(new.user_id,role_name,'add');
    return new;
  elsif tg_op='DELETE' then
    select ar.role_key,ar.employee_role into role_name,employee_role
      from public.app_roles ar where ar.id=old.role_id;
    if not coalesce(employee_role,false) then return old; end if;
    insert into public.role_sync_queue(user_id,role_key,action) values(old.user_id,role_name,'remove');
    return old;
  end if;
  return new;
end;
$$;

create or replace function public.sync_discord_roles()
returns void language plpgsql security definer set search_path=public
as $$
begin
  if auth.uid() is null or not public.current_user_has_tier(4) then raise exception 'Full Admin tier required'; end if;
  insert into public.role_sync_queue(user_id,role_key,action,source)
  select u.id,keys.role_key,'sync','admin' from public.users u cross join (
    select role_key from public.app_roles where employee_role or membership_role
    union select 'rank:'||r.rank_key from public.ranks r join public.app_roles ar
      on ar.role_key=r.department_key where ar.employee_role
    union select jsonb_object_keys(setting_value) from public.system_settings
      where setting_key in ('discord_role_ids','discord_role_names')
  ) keys
  where keys.role_key in (
    select role_key from public.app_roles where employee_role or membership_role
    union select 'rank:'||r.rank_key from public.ranks r join public.app_roles ar
      on ar.role_key=r.department_key where ar.employee_role
  );
end;
$$;

create or replace function public.sync_user_roles(target_user uuid)
returns void language plpgsql security definer set search_path=public
as $$
begin
  if auth.uid() is null or (target_user<>auth.uid() and not public.current_user_has_tier(4)) then
    raise exception 'You may only resync your own roles';
  end if;
  insert into public.role_sync_queue(user_id,role_key,action,source)
  select target_user,keys.role_key,'sync','admin' from (
    select role_key from public.app_roles where employee_role or membership_role
    union select 'rank:'||r.rank_key from public.ranks r join public.app_roles ar
      on ar.role_key=r.department_key where ar.employee_role
    union select jsonb_object_keys(setting_value) from public.system_settings
      where setting_key in ('discord_role_ids','discord_role_names')
  ) keys
  where keys.role_key in (
    select role_key from public.app_roles where employee_role or membership_role
    union select 'rank:'||r.rank_key from public.ranks r join public.app_roles ar
      on ar.role_key=r.department_key where ar.employee_role
  );
end;
$$;

create or replace function public.bot_sync_discord_member(
  discord_id text,role_keys text[],rank_name text,managed_role_keys text[]
)
returns void language plpgsql security definer set search_path=public
as $$
declare target uuid; key text;
begin
  if role_keys is null or managed_role_keys is null then raise exception 'Role sync keys are required'; end if;
  if exists(select 1 from unnest(managed_role_keys) requested(role_key)
    where not (
      exists(select 1 from public.app_roles ar where ar.role_key=requested.role_key and (ar.employee_role or ar.membership_role))
      or exists(select 1 from public.ranks r join public.app_roles ar on ar.role_key=r.department_key
        where ('rank:'||r.rank_key)=requested.role_key and ar.employee_role)
    )) then raise exception 'Only employee roles, membership roles, and employee ranks may be managed'; end if;
  if exists(select 1 from unnest(role_keys) requested(role_key)
    where not (requested.role_key=any(managed_role_keys))) then raise exception 'Cannot sync an unmanaged Discord role'; end if;
  select id into target from public.users where discord_user_id=discord_id;
  if target is null then raise exception 'Discord user is not linked to a portal account'; end if;
  if rank_name is not null and not exists(select 1 from public.ranks r join public.app_roles ar
    on ar.role_key=r.department_key where r.rank_key=rank_name and ar.employee_role) then
    raise exception 'Only employee ranks may be synchronized from Discord';
  end if;
  perform set_config('app.role_sync_source','discord_bot',true);
  delete from public.user_roles where user_id=target and role_id in (
    select id from public.app_roles where role_key=any(managed_role_keys) and employee_role
  ) and not exists(select 1 from public.app_roles where id=public.user_roles.role_id
    and role_key=any(role_keys) and employee_role);
  foreach key in array role_keys loop
    insert into public.user_roles(user_id,role_id,source)
    select target,id,'discord' from public.app_roles where role_key=key and employee_role
    on conflict(user_id,role_id) do update set source='discord';
  end loop;
  if rank_name is not null then
    update public.users set rank_id=(select id from public.ranks where rank_key=rank_name) where id=target;
  else
    update public.users u set rank_id=null where u.id=target and exists(
      select 1 from public.ranks r join public.app_roles ar on ar.role_key=r.department_key
      where r.id=u.rank_id and ('rank:'||r.rank_key)=any(managed_role_keys) and ar.employee_role);
  end if;
end;
$$;

create or replace function public.purchase_store_item_for_user(target_user uuid,item_name text,item_kind text)
returns bigint language plpgsql security definer set search_path=public
as $$
declare price bigint; expiry_days integer; settings_key text; amount_text text; tiers jsonb;
  active_tier text; tier_config jsonb; discount numeric:=0; active_membership public.vip_memberships%rowtype;
begin
  perform 1 from public.users where id=target_user for update;
  if not found then raise exception 'User not found'; end if;
  select setting_value into tiers from public.system_settings where setting_key='membership_tiers';
  if item_kind in ('membership','vip') then
    item_name:=case lower(item_name)
      when 'frequent flyer' then 'frequent_flyer'
      when 'executive club' then 'executive_club'
      when 'vip' then 'vip_member_status'
      when 'vip member status' then 'vip_member_status'
      else item_name end;
    if item_name not in ('frequent_flyer','executive_club','vip_member_status') then raise exception 'Unknown membership tier'; end if;
    select * into active_membership from public.vip_memberships
      where user_id=target_user and expires_at>now() order by expires_at desc limit 1 for update;
    if found then
      if array_position(array['frequent_flyer','executive_club','vip_member_status'],item_name)
        <=array_position(array['frequent_flyer','executive_club','vip_member_status'],active_membership.membership_tier) then
        raise exception 'Only a higher membership tier can replace your active membership';
      end if;
      perform set_config('app.reason','Membership upgraded to '||item_name,true);
      update public.vip_memberships set expires_at=now() where id=active_membership.id;
    end if;
    tier_config:=tiers->item_name;
    if tier_config is null then raise exception 'Membership tier is not configured'; end if;
    price:=(tier_config->>'price')::bigint;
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
    if item_kind='ticket' and not exists(select 1 from public.class_unlocks where user_id=target_user and class_name=item_name) then raise exception 'Unlock this class first'; end if;
    if item_kind='charter' and not exists(select 1 from public.class_unlocks where user_id=target_user and class_name='Private Jet Exclusive') then raise exception 'Unlock Private Jet Exclusive first'; end if;
    select membership_tier into active_tier from public.vip_memberships
      where user_id=target_user and expires_at>now() order by expires_at desc limit 1;
    tier_config:=tiers->active_tier;
    settings_key:=case when item_kind='ticket' then 'ticket_prices' else 'charter_tickets' end;
    select setting_value->>item_name into amount_text from public.system_settings where setting_key=settings_key;
    if amount_text is null or amount_text='null' then raise exception 'Unknown or unavailable ticket'; end if;
    price:=amount_text::bigint;
    if active_tier is not null then
      discount:=case when item_kind='ticket' then coalesce((tier_config->>'ticket_discount_percent')::numeric,0)
        else coalesce((tier_config->>'charter_discount_percent')::numeric,0) end;
      price:=round(price*(100-discount)/100)::bigint;
    end if;
    update public.users set wallet_balance=wallet_balance-price where id=target_user and wallet_balance>=price;
    if not found then raise exception 'Insufficient balance'; end if;
    select (setting_value #>> '{}')::integer into expiry_days from public.system_settings
      where setting_key=case when item_kind='ticket' then 'ticket_expiry_days' else 'charter_expiry_days' end;
    if active_tier is not null then
      expiry_days:=(tier_config->>case when item_kind='ticket' then 'class_ticket_expiry_days' else 'charter_ticket_expiry_days' end)::integer;
    end if;
    perform set_config('app.reason','Purchased '||item_kind||' ticket: '||item_name,true);
    insert into public.ticket_inventory(user_id,ticket_kind,ticket_name,purchase_price,expires_at)
      values(target_user,case when item_kind='ticket' then 'class' else 'charter' end,item_name,price,
        now()+make_interval(days=>coalesce(expiry_days,case when item_kind='ticket' then 7 else 14 end)));
  else raise exception 'Invalid store item'; end if;
  return price;
end;
$$;

create or replace function public.purchase_store_item(item_name text,item_kind text)
returns void language plpgsql security definer set search_path=public
as $$
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  perform public.purchase_store_item_for_user(auth.uid(),item_name,item_kind);
end;
$$;

create or replace function public.bot_purchase_store_item(discord_id text,item_name text,item_kind text)
returns void language plpgsql security definer set search_path=public
as $$
declare target uuid;
begin
  select id into target from public.users where discord_user_id=discord_id;
  if target is null then raise exception 'Link your Discord account on the website first'; end if;
  perform public.purchase_store_item_for_user(target,item_name,item_kind);
end;
$$;

create or replace function public.bot_claim_reward(discord_id text,reward_action text)
returns jsonb language plpgsql security definer set search_path=public
as $$
declare uid uuid; cooldown interval; last_used timestamptz; reward bigint; active_tier text; bonus_percent numeric;
begin
  if reward_action not in ('work','daily') then raise exception 'Invalid reward'; end if;
  perform pg_advisory_xact_lock(hashtext(discord_id||':'||reward_action));
  select id into uid from public.users where discord_user_id=discord_id for update;
  if uid is null then raise exception 'Link Discord account by signing in to the website first'; end if;
  cooldown:=case when reward_action='work' then interval '1 hour' else interval '24 hours' end;
  select last_used_at into last_used from public.bot_economy_cooldowns where discord_user_id=discord_id and action=reward_action;
  if last_used is not null and last_used+cooldown>now() then
    return jsonb_build_object('ok',false,'retry_at',last_used+cooldown);
  end if;
  reward:=case when reward_action='work' then 50+floor(random()*51)::integer else 300+floor(random()*201)::integer end;
  select membership_tier into active_tier from public.vip_memberships
    where user_id=uid and expires_at>now() order by expires_at desc limit 1;
  if active_tier is not null then
    select (setting_value->active_tier->>'work_daily_bonus_percent')::numeric into bonus_percent
      from public.system_settings where setting_key='membership_tiers';
    reward:=round(reward*(100+coalesce(bonus_percent,0))/100)::bigint;
  end if;
  insert into public.bot_economy_cooldowns(discord_user_id,action,last_used_at) values(discord_id,reward_action,now())
    on conflict(discord_user_id,action) do update set last_used_at=excluded.last_used_at;
  update public.users set wallet_balance=wallet_balance+reward where id=uid;
  return jsonb_build_object('ok',true,'reward',reward);
end;
$$;

create or replace function public.claim_vip_reward_for_user(target_user uuid)
returns jsonb language plpgsql security definer set search_path=public
as $$
declare membership public.vip_memberships%rowtype; settings jsonb; reward_amount bigint; reward_cap bigint;
  reward bigint; interval_hours integer; retry_at timestamptz;
begin
  select * into membership from public.vip_memberships
    where user_id=target_user and membership_tier='vip_member_status' and expires_at>now()
    order by expires_at desc limit 1 for update;
  if not found then raise exception 'No active VIP membership'; end if;
  select setting_value->'vip_member_status' into settings from public.system_settings where setting_key='membership_tiers';
  if settings is null then raise exception 'VIP membership is not configured'; end if;
  reward_amount:=(settings->>'reward_amount')::bigint;
  reward_cap:=(settings->>'reward_cap')::bigint;
  interval_hours:=(settings->>'reward_interval_hours')::integer;
  if membership.total_earned>=reward_cap then
    return jsonb_build_object('ok',false,'message','VIP payout cap reached','total_earned',membership.total_earned,'reward_cap',reward_cap);
  end if;
  if membership.last_claim_at is not null then
    retry_at:=membership.last_claim_at+make_interval(hours=>interval_hours);
    if retry_at>now() then return jsonb_build_object('ok',false,'retry_at',retry_at); end if;
  end if;
  reward:=least(reward_amount,reward_cap-membership.total_earned);
  update public.vip_memberships set last_claim_at=now(),total_earned=total_earned+reward where id=membership.id;
  update public.users set wallet_balance=wallet_balance+reward where id=target_user;
  return jsonb_build_object('ok',true,'reward',reward,'total_earned',membership.total_earned+reward,
    'reward_cap',reward_cap,'expires_at',membership.expires_at);
end;
$$;

create or replace function public.claim_executive_weekly_ticket(requested_class text)
returns jsonb language plpgsql security definer set search_path=public
as $$
declare membership public.vip_memberships%rowtype; config jsonb; ticket_days integer;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  select * into membership from public.vip_memberships where user_id=auth.uid()
    and membership_tier='executive_club' and expires_at>now() order by expires_at desc limit 1 for update;
  if not found then raise exception 'An active Executive Club membership is required'; end if;
  select setting_value->'executive_club' into config from public.system_settings where setting_key='membership_tiers';
  if membership.last_weekly_ticket_at is not null and
    membership.last_weekly_ticket_at+make_interval(days=>(config->>'weekly_free_ticket_cooldown_days')::integer)>now() then
    return jsonb_build_object('ok',false,'retry_at',membership.last_weekly_ticket_at+
      make_interval(days=>(config->>'weekly_free_ticket_cooldown_days')::integer));
  end if;
  if requested_class not in ('Economy','Premium Economy') then raise exception 'Choose Economy or Premium Economy'; end if;
  if not exists(select 1 from public.class_unlocks where user_id=auth.uid() and class_name=requested_class) then
    raise exception 'Unlock this class before claiming its free ticket';
  end if;
  select (setting_value #>> '{}')::integer into ticket_days from public.system_settings where setting_key='ticket_expiry_days';
  perform set_config('app.reason','Executive Club weekly free ticket claimed',true);
  insert into public.ticket_inventory(user_id,ticket_kind,ticket_name,purchase_price,expires_at)
    values(auth.uid(),'class',requested_class,0,now()+make_interval(days=>coalesce(ticket_days,7)));
  update public.vip_memberships set last_weekly_ticket_at=now() where id=membership.id;
  return jsonb_build_object('ok',true,'ticket_name',requested_class);
end;
$$;

create or replace function public.book_flight(target_flight uuid,requested_class text)
returns public.bookings language plpgsql security definer set search_path=public
as $$
declare f public.flights%rowtype; t public.ticket_inventory%rowtype; result public.bookings%rowtype;
  assigned_seat text; has_priority boolean;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  select * into f from public.flights where id=target_flight for update;
  if not found or f.status not in ('Scheduled','Boarding') then raise exception 'Flight is not bookable'; end if;
  if coalesce((f.class_availability->>requested_class)::boolean,false) is not true then raise exception 'Class is unavailable'; end if;
  if not exists(select 1 from public.class_unlocks where user_id=auth.uid() and class_name=requested_class) then raise exception 'Unlock this class before booking'; end if;
  if (select count(*) from public.bookings where flight_id=f.id and status='Booked')>=f.passenger_capacity then raise exception 'Flight is full'; end if;
  if exists(select 1 from public.bookings where flight_id=f.id and user_id=auth.uid() and status='Booked') then raise exception 'Already booked'; end if;
  select ((seats.seat_index-1)/6+1)::text||substr('ABCDEF',((seats.seat_index-1)%6)+1,1)
    into assigned_seat from generate_series(1,f.passenger_capacity) seats(seat_index)
    where not exists(select 1 from public.bookings b where b.flight_id=f.id
      and b.seat_number=((seats.seat_index-1)/6+1)::text||substr('ABCDEF',((seats.seat_index-1)%6)+1,1))
    order by seats.seat_index limit 1;
  if assigned_seat is null then raise exception 'No seats remain on this flight'; end if;
  select exists(select 1 from public.vip_memberships where user_id=auth.uid()
    and membership_tier='executive_club' and expires_at>now()) into has_priority;
  select * into t from public.ticket_inventory where user_id=auth.uid() and ticket_kind='class'
    and ticket_name=requested_class and used_at is null and (expires_at is null or expires_at>now())
    order by expires_at nulls first,purchased_at for update limit 1;
  if not found then raise exception 'No valid ticket for this class'; end if;
  insert into public.bookings(flight_id,user_id,ticket_id,ticket_class,seat_number,priority_boarding)
    values(f.id,auth.uid(),t.id,requested_class,assigned_seat,has_priority) returning * into result;
  update public.ticket_inventory set used_at=now(),booking_id=result.id where id=t.id;
  return result;
end;
$$;

create or replace function public.cancel_booking(target_booking uuid)
returns bigint language plpgsql security definer set search_path=public
as $$
declare booked public.bookings%rowtype; flight_status text; purchase_price bigint; refund bigint; base_price bigint;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  select * into booked from public.bookings where id=target_booking and user_id=auth.uid() for update;
  if not found or booked.status<>'Booked' then raise exception 'Active booking not found'; end if;
  select status into flight_status from public.flights where id=booked.flight_id for update;
  if flight_status not in ('Scheduled','Boarding') then raise exception 'Bookings can only be canceled before departure'; end if;
  if booked.ticket_id is not null then
    select ti.purchase_price into purchase_price from public.ticket_inventory ti where ti.id=booked.ticket_id;
  end if;
  if purchase_price is null then
    select (setting_value->>booked.ticket_class)::bigint into base_price
      from public.system_settings where setting_key='ticket_prices';
    purchase_price:=coalesce(base_price,0);
  end if;
  refund:=round(purchase_price*0.25)::bigint;
  perform set_config('app.reason','Passenger canceled booking; 25% ticket-price refund',true);
  update public.bookings set status='Canceled',canceled_at=now() where id=booked.id;
  update public.users set wallet_balance=wallet_balance+refund where id=auth.uid();
  return refund;
end;
$$;

create or replace function public.refund_unused_ticket(target_ticket uuid)
returns bigint language plpgsql security definer set search_path=public
as $$
declare ticket public.ticket_inventory%rowtype; base_price bigint; refund bigint; price_setting text;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  select * into ticket from public.ticket_inventory where id=target_ticket
    and user_id=auth.uid() and used_at is null for update;
  if not found then raise exception 'Unused ticket not found'; end if;
  base_price:=ticket.purchase_price;
  if base_price is null then
    price_setting:=case when ticket.ticket_kind='class' then 'ticket_prices' else 'charter_tickets' end;
    select (setting_value->>ticket.ticket_name)::bigint into base_price
      from public.system_settings where setting_key=price_setting;
  end if;
  refund:=round(coalesce(base_price,0)*0.25)::bigint;
  perform set_config('app.reason','Unused ticket returned; 25% purchase-price refund',true);
  delete from public.ticket_inventory where id=ticket.id;
  update public.users set wallet_balance=wallet_balance+refund where id=auth.uid();
  return refund;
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
declare request public.private_jet_requests%rowtype; ticket public.ticket_inventory%rowtype; refund bigint; base_price bigint;
begin
  if auth.uid() is null then raise exception 'Sign in required'; end if;
  select * into request from public.private_jet_requests where id=request_id
    and user_id=auth.uid() and status='Pending' for update;
  if not found then raise exception 'Pending charter request not found'; end if;
  select * into ticket from public.ticket_inventory where id=request.ticket_id for update;
  if not found then raise exception 'The charter ticket is no longer available'; end if;
  base_price:=ticket.purchase_price;
  if base_price is null then
    select (setting_value->>ticket.ticket_name)::bigint into base_price
      from public.system_settings where setting_key='charter_tickets';
  end if;
  refund:=round(coalesce(base_price,0)*0.25)::bigint;
  perform set_config('app.reason','Passenger canceled charter request; 25% ticket-price refund',true);
  update public.private_jet_requests set status='Canceled' where id=request.id;
  update public.users set wallet_balance=wallet_balance+refund where id=auth.uid();
  return refund;
end;
$$;

create or replace function public.bot_reconcile_expired_vip_roles()
returns void language plpgsql security definer set search_path=public
as $$
begin
  with expired as (
    update public.vip_memberships set expiry_role_sync_queued_at=now()
    where expires_at<=now() and expiry_role_sync_queued_at is null
    returning user_id,membership_tier
  )
  insert into public.role_sync_queue(user_id,role_key,action,source)
  select distinct user_id,case membership_tier when 'executive_club' then 'executive_club' else 'vip' end,'sync','admin'
  from expired;
end;
$$;

create or replace function public.set_system_setting(setting_name text,setting_value jsonb,reason text)
returns void language plpgsql security definer set search_path=public
as $$
declare entry record; numeric_value numeric; config_key text; field_name text;
begin
  if not public.current_user_has_tier(4) then raise exception 'Full Admin tier required'; end if;
  if trim(coalesce(reason,''))='' then raise exception 'A reason is required'; end if;
  if setting_name in ('base_robux_rate','reapply_cooldown_days','shift_safety_cap_hours','ticket_expiry_days','charter_expiry_days') then
    if jsonb_typeof(setting_value)<>'number' then raise exception 'Setting must be a JSON number'; end if;
    numeric_value:=(setting_value #>> '{}')::numeric;
    if numeric_value<0 or (setting_name in ('ticket_expiry_days','charter_expiry_days','shift_safety_cap_hours') and numeric_value=0)
      or (setting_name in ('reapply_cooldown_days','ticket_expiry_days','charter_expiry_days') and numeric_value<>trunc(numeric_value)) then
      raise exception 'Setting value is outside its valid range';
    end if;
  elsif setting_name='membership_tiers' then
    if jsonb_typeof(setting_value)<>'object' then raise exception 'Membership settings must be a JSON object'; end if;
    foreach config_key in array array['frequent_flyer','executive_club','vip_member_status'] loop
      if jsonb_typeof(setting_value->config_key) is distinct from 'object' then raise exception 'All three membership tiers must be configured'; end if;
      foreach field_name in array array['price','duration_days','ticket_discount_percent','charter_discount_percent',
        'class_ticket_expiry_days','charter_ticket_expiry_days','work_daily_bonus_percent','weekly_free_ticket_cooldown_days',
        'reward_amount','reward_interval_hours','reward_cap'] loop
        if jsonb_typeof((setting_value->config_key)->field_name) is distinct from 'number' then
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
  update public.system_settings set setting_value=set_system_setting.setting_value,updated_by=auth.uid(),updated_at=now()
    where setting_key=setting_name;
  if not found then raise exception 'Setting not found'; end if;
end;
$$;

create or replace function public.search_audit_logs(search_text text,page_limit integer,page_offset integer)
returns table(log_id bigint,actor_user_id uuid,actor_name text,occurred_at timestamptz,
  target_type text,target_id text,target_name text,field_changed text,old_value jsonb,new_value jsonb,reason_note text)
language plpgsql stable security definer set search_path=public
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

revoke all on function public.purchase_store_item_for_user(uuid,text,text) from public,anon,authenticated,service_role;
revoke all on function public.claim_executive_weekly_ticket(text) from public,anon;
grant execute on function public.claim_executive_weekly_ticket(text) to authenticated;
revoke all on function public.cancel_booking(uuid),public.refund_unused_ticket(uuid) from public,anon;
grant execute on function public.cancel_booking(uuid),public.refund_unused_ticket(uuid) to authenticated;
revoke all on function public.cancel_my_jet_request(uuid) from public,anon;
grant execute on function public.cancel_my_jet_request(uuid) to authenticated;
revoke all on function public.get_jet_request_queue(),public.cancel_jet_request(uuid,text) from public,anon,authenticated;
grant execute on function public.get_jet_request_queue(),public.cancel_jet_request(uuid,text) to authenticated;
revoke execute on function public.bot_sync_discord_member(text,text[],text,text[]),
  public.bot_claim_reward(text,text),public.bot_purchase_store_item(text,text,text),
  public.bot_reconcile_expired_vip_roles(),public.claim_vip_reward_for_user(uuid)
  from public,anon,authenticated;
grant execute on function public.bot_sync_discord_member(text,text[],text,text[]),
  public.bot_claim_reward(text,text),public.bot_purchase_store_item(text,text,text),
  public.bot_reconcile_expired_vip_roles() to service_role;
revoke execute on function public.purchase_store_item(text,text),public.claim_vip_reward(),
  public.sync_discord_roles(),public.sync_user_roles(uuid),public.set_system_setting(text,jsonb,text)
  from public,anon,authenticated;
grant execute on function public.purchase_store_item(text,text),public.claim_vip_reward(),
  public.sync_discord_roles(),public.sync_user_roles(uuid),public.set_system_setting(text,jsonb,text)
  to authenticated;
