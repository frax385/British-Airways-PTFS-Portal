update public.app_roles
set employee_role = role_key = any(array[
  'pilot','atc','ground_operations','flight_attendant','escort_pilot',
  'coast_guard','boarding_agent','airport_worker','employee'
]::text[])
where role_key = any(array[
  'pilot','atc','ground_operations','flight_attendant','escort_pilot',
  'coast_guard','boarding_agent','airport_worker','employee',
  'staff','employee_portal_registered','flight_booked','vip','trusted',
  'certified','certified_pilot_trainer','advertised_content_creator',
  'flight_host','hr','employee_manager','full_admin'
]::text[]);

update public.system_settings s
set setting_value = coalesce((
  select jsonb_object_agg(item.key,item.value)
  from jsonb_each(s.setting_value) item
  where item.key in (
    select role_key from public.app_roles where employee_role
    union select 'rank:'||r.rank_key from public.ranks r
      join public.app_roles ar on ar.role_key=r.department_key where ar.employee_role
    union select 'flight_host'
    union select 'full_admin'
  )
), '{}'::jsonb)
where setting_key in ('discord_role_ids','discord_role_names');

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

create or replace function public.sync_discord_roles()
returns void language plpgsql security definer set search_path = public
as $$
begin
  if auth.uid() is null or not public.current_user_has_tier(4) then raise exception 'Full Admin tier required'; end if;
  insert into public.role_sync_queue(user_id,role_key,action,source)
  select u.id,keys.role_key,'sync','admin'
  from public.users u
  cross join (
    select role_key from public.app_roles where employee_role
    union select 'rank:'||r.rank_key from public.ranks r
      join public.app_roles ar on ar.role_key=r.department_key where ar.employee_role
    union select jsonb_object_keys(setting_value) from public.system_settings where setting_key in ('discord_role_ids','discord_role_names')
  ) keys
  where keys.role_key in (
    select role_key from public.app_roles where employee_role
    union select 'rank:'||r.rank_key from public.ranks r
      join public.app_roles ar on ar.role_key=r.department_key where ar.employee_role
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
    select role_key from public.app_roles where employee_role
    union select 'rank:'||r.rank_key from public.ranks r
      join public.app_roles ar on ar.role_key=r.department_key where ar.employee_role
    union select jsonb_object_keys(setting_value) from public.system_settings where setting_key in ('discord_role_ids','discord_role_names')
  ) keys
  where keys.role_key in (
    select role_key from public.app_roles where employee_role
    union select 'rank:'||r.rank_key from public.ranks r
      join public.app_roles ar on ar.role_key=r.department_key where ar.employee_role
  );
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
      exists (select 1 from public.app_roles ar where ar.role_key=requested.role_key and ar.employee_role)
      or exists (
        select 1 from public.ranks r join public.app_roles ar on ar.role_key=r.department_key
        where ('rank:'||r.rank_key)=requested.role_key and ar.employee_role
      )
    )
  ) then
    raise exception 'Only employee roles and employee ranks may be managed by Discord sync';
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
  delete from public.user_roles where user_id=target
    and role_id in (
      select id from public.app_roles where role_key=any(managed_role_keys) and employee_role
    )
    and not exists (
      select 1 from public.app_roles
      where id=public.user_roles.role_id and role_key=any(role_keys) and employee_role
    );
  foreach key in array role_keys loop
    insert into public.user_roles(user_id,role_id,source)
    select target,id,'discord' from public.app_roles where role_key=key and employee_role
    on conflict(user_id,role_id) do update set source='discord';
  end loop;
  if rank_name is not null then
    update public.users set rank_id=(select id from public.ranks where rank_key=rank_name) where id=target;
  else
    update public.users u set rank_id=null
      where u.id=target and exists (
        select 1 from public.ranks r join public.app_roles ar on ar.role_key=r.department_key
        where r.id=u.rank_id and ('rank:'||r.rank_key)=any(managed_role_keys) and ar.employee_role
      );
  end if;
end;
$$;

drop function if exists public.search_audit_logs(text,integer,integer);
create function public.search_audit_logs(search_text text, page_limit integer, page_offset integer)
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
      when l.target_type in ('users','user_roles','applications') then
        coalesce(nullif(trim(target_user.roblox_username),''),nullif(trim(target_user.discord_display_name),''),
          case when l.target_type='applications' then 'Application applicant' else 'Unknown user' end)
      when l.target_type='flights' then coalesce(f.flight_number,'Flight')
      else l.target_type
    end,
    l.field_changed,l.old_value,l.new_value,l.reason_note
    from public.audit_logs l
    left join public.users actor on actor.id=l.actor_user_id
    left join public.applications app on l.target_type='applications' and app.id::text=l.target_id
    left join public.users target_user on target_user.id::text=case
      when l.target_type in ('users','user_roles') then l.target_id
      when l.target_type='applications' then coalesce(app.user_id::text,l.old_value->>'user_id',l.new_value->>'user_id')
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

revoke all on function public.bot_sync_discord_member(text,text[],text,text[])
  from public, anon, authenticated;
grant execute on function public.bot_sync_discord_member(text,text[],text,text[])
  to service_role;
revoke all on function public.search_audit_logs(text,integer,integer)
  from public, anon, authenticated;
grant execute on function public.search_audit_logs(text,integer,integer)
  to authenticated;
