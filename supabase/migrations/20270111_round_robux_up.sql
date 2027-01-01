create or replace function public.close_clock_session()
returns trigger language plpgsql security definer set search_path = public
as $$
declare mins integer; rate numeric; earned numeric;
begin
  if old.clocked_out_at is null and new.clocked_out_at is not null then
    mins := greatest(0, floor(extract(epoch from (new.clocked_out_at - new.clocked_in_at))/60)::integer);
    rate := public.effective_robux_rate(new.user_id);
    earned := ceil(mins::numeric * rate / 60);
    new.minutes_worked := mins;
    new.effective_robux_rate := rate;
    new.robux_earned := earned;
    update public.users set
      robux_owed = robux_owed + earned,
      total_robux_earned = total_robux_earned + earned,
      total_flight_minutes = total_flight_minutes + mins
    where id = new.user_id;
  end if;
  return new;
end;
$$;

create or replace function public.adjust_clock_session(session_id uuid, new_clocked_in_at timestamptz, new_clocked_out_at timestamptz, reason text)
returns void language plpgsql security definer set search_path = public
as $$
declare s public.clock_sessions%rowtype; mins integer; rate numeric; earned numeric;
begin
  if not public.current_user_has_tier(3) then raise exception 'Employee Management tier required'; end if;
  if trim(coalesce(reason,''))='' then raise exception 'A reason is required'; end if;
  perform set_config('app.reason',reason,true);
  select * into s from public.clock_sessions where id=session_id for update;
  if not found then raise exception 'Shift not found'; end if;
  if new_clocked_out_at is not null and new_clocked_out_at < new_clocked_in_at then raise exception 'Clock-out must be after clock-in'; end if;
  if s.clocked_out_at is null then
    update public.clock_sessions set clocked_in_at=new_clocked_in_at,clocked_out_at=new_clocked_out_at,
      adjusted_by=auth.uid(),adjustment_reason=reason where id=session_id;
  else
    if new_clocked_out_at is null then
      mins := 0;
      earned := 0;
    else
      mins := floor(extract(epoch from (new_clocked_out_at-new_clocked_in_at))/60)::integer;
      earned := ceil(mins::numeric*public.effective_robux_rate(s.user_id)/60);
    end if;
    rate := public.effective_robux_rate(s.user_id);
    update public.users set
      robux_owed=greatest(0,robux_owed-coalesce(s.robux_earned,0)+earned),
      total_robux_earned=greatest(0,total_robux_earned-coalesce(s.robux_earned,0)+earned),
      total_flight_minutes=greatest(0,total_flight_minutes-coalesce(s.minutes_worked,0)+mins)
    where id=s.user_id;
    update public.clock_sessions set clocked_in_at=new_clocked_in_at,clocked_out_at=new_clocked_out_at,
      minutes_worked=case when new_clocked_out_at is null then null else mins end,
      effective_robux_rate=rate,robux_earned=earned,adjusted_by=auth.uid(),adjustment_reason=reason where id=session_id;
  end if;
end;
$$;
