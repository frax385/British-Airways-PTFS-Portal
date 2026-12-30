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

revoke all on function public.adjust_wallet_balance(uuid,bigint,text) from public, anon, authenticated;
grant execute on function public.adjust_wallet_balance(uuid,bigint,text) to authenticated;
