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
    insert into public.aircraft_licenses(user_id,aircraft,granted_by) values(target_user,trim(value),auth.uid())
    on conflict(user_id,aircraft) do nothing;
  elsif action_name='remove_license' then
    delete from public.aircraft_licenses where id=value::uuid;
    if not found then raise exception 'License not found'; end if;
  else raise exception 'Unsupported employee operation'; end if;
end;
$$;
