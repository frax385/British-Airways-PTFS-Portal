create table if not exists public.flight_wallet_rewards (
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
create index if not exists flight_wallet_rewards_pending_idx
  on public.flight_wallet_rewards(status,created_at) where status='pending';

alter table public.flight_wallet_rewards enable row level security;
drop policy if exists "Flight hosts read wallet reward queue" on public.flight_wallet_rewards;
create policy "Flight hosts read wallet reward queue"
  on public.flight_wallet_rewards for select using (public.current_user_has_tier(1));
revoke all on public.flight_wallet_rewards from anon, authenticated;
grant select on public.flight_wallet_rewards to authenticated;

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
drop trigger if exists flights_queue_wallet_rewards on public.flights;
create trigger flights_queue_wallet_rewards after update of status on public.flights
for each row execute function public.queue_flight_wallet_rewards();
drop trigger if exists audit_flight_wallet_rewards on public.flight_wallet_rewards;
create trigger audit_flight_wallet_rewards after insert or update or delete on public.flight_wallet_rewards
for each row execute function public.write_audit_row();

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

revoke all on function public.queue_flight_wallet_rewards() from public, anon, authenticated;
revoke all on function public.approve_flight_wallet_rewards(uuid,text) from public, anon, authenticated;
grant execute on function public.approve_flight_wallet_rewards(uuid,text) to authenticated;
