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

revoke all on function public.set_member_staff_tier(uuid,smallint,text) from public, anon;
grant execute on function public.set_member_staff_tier(uuid,smallint,text) to authenticated;
