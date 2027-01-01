alter table public.bot_heartbeats
  add column if not exists aircraft_license_sync_completed boolean not null default false;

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
drop trigger if exists aircraft_licenses_queue_role_sync on public.aircraft_licenses;
create trigger aircraft_licenses_queue_role_sync after insert or delete on public.aircraft_licenses
for each row execute function public.enqueue_aircraft_license_role_sync();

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

insert into public.role_sync_queue(user_id,role_key,action,source)
select al.user_id,'license:'||al.aircraft,'sync','admin'
from public.aircraft_licenses al
join public.users u on u.id=al.user_id
where u.discord_user_id is not null
  and al.aircraft=any(array[
  'A-350 License','A-320 License','A-380 License','B-747 License','B-787 License',
  'B-777 License','ATR-72 License','DHC-6 License','Concorde License'
]::text[]);
