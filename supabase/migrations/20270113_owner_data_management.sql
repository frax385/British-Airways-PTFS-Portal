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
