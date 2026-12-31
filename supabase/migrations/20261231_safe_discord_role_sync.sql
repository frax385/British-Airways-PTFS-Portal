update public.system_settings
set setting_value = '{"hr":"HR / Applications","employee_manager":"Employee Management"}'::jsonb
  || coalesce(setting_value, '{}'::jsonb)
where setting_key = 'discord_role_names';

revoke all on function public.bot_sync_discord_member(text,text[],text)
  from public, anon, authenticated, service_role;
drop function if exists public.bot_sync_discord_member(text,text[],text);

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
    select 1 from unnest(role_keys) requested(role_key)
    where not (requested.role_key = any(managed_role_keys))
  ) then
    raise exception 'Cannot sync an unmanaged Discord role';
  end if;

  select id into target from public.users where discord_user_id=discord_id;
  if target is null then
    raise exception 'Discord user is not linked to a portal account';
  end if;

  perform set_config('app.role_sync_source','discord_bot',true);
  delete from public.user_roles where user_id=target
    and role_id in (
      select id from public.app_roles where role_key=any(managed_role_keys)
    )
    and not exists (
      select 1 from public.app_roles
      where id=public.user_roles.role_id and role_key=any(role_keys)
    );

  foreach key in array role_keys loop
    insert into public.user_roles(user_id,role_id,source)
    select target,id,'discord' from public.app_roles where role_key=key
    on conflict(user_id,role_id) do update set source='discord';
  end loop;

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

revoke all on function public.bot_sync_discord_member(text,text[],text,text[])
  from public, anon, authenticated;
grant execute on function public.bot_sync_discord_member(text,text[],text,text[])
  to service_role;
