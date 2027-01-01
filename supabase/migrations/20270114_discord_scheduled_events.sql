begin;

alter table public.flights
  add column if not exists discord_event_id text;

create table if not exists public.flight_event_cleanup_queue (
  id bigint generated always as identity primary key,
  discord_event_id text not null unique,
  status text not null default 'pending' check (status in ('pending','processing','done','failed')),
  attempts integer not null default 0,
  error_message text,
  created_at timestamptz not null default now(),
  processing_at timestamptz,
  processed_at timestamptz
);
create index if not exists flight_event_cleanup_pending_idx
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

drop trigger if exists flights_queue_discord_event_cleanup on public.flights;
create trigger flights_queue_discord_event_cleanup before delete on public.flights
for each row execute function public.enqueue_deleted_flight_event_cleanup();
revoke all on function public.enqueue_deleted_flight_event_cleanup() from public,anon,authenticated;

insert into public.flight_sync_queue(flight_id)
select f.id
from public.flights f
where f.status in ('Scheduled','Boarding','Departing')
  and f.departure_at>now()
  and not exists(
    select 1 from public.flight_sync_queue q
    where q.flight_id=f.id and q.status in ('pending','processing')
  );

alter table public.flight_event_cleanup_queue enable row level security;
revoke all on public.flight_event_cleanup_queue from anon,authenticated;
grant all on public.flight_event_cleanup_queue to service_role;
grant usage, select on sequence public.flight_event_cleanup_queue_id_seq to service_role;

commit;
