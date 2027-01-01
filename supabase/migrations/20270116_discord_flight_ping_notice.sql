begin;

alter table public.flights
  add column if not exists discord_event_notice_sent boolean not null default true;

alter table public.flights
  alter column discord_event_notice_sent set default false;

commit;
