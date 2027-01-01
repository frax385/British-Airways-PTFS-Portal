do $migration$
declare
  function_body text;
  original_pattern constant text := 'where[[:space:]]+challenge_id[[:space:]]*=[[:space:]]*owner_delete_record[.]challenge_id[[:space:]]*;';
  fixed_pattern constant text := 'where[[:space:]]+private[.]owner_delete_challenges[.]challenge_id[[:space:]]*=[[:space:]]*owner_delete_record[.]challenge_id[[:space:]]*;';
  fixed_clause constant text := 'where private.owner_delete_challenges.challenge_id=owner_delete_record.challenge_id;';
  original_matches bigint;
  fixed_matches bigint;
begin
  select p.prosrc
    into function_body
    from pg_proc p
    where p.oid = 'public.owner_delete_record(text,jsonb,text,uuid)'::regprocedure;

  if function_body is null then
    raise exception 'public.owner_delete_record(text,jsonb,text,uuid) was not found';
  end if;

  select count(*) into original_matches
    from regexp_matches(function_body, original_pattern, 'g');
  select count(*) into fixed_matches
    from regexp_matches(function_body, fixed_pattern, 'g');

  if original_matches = 0 and fixed_matches > 0 then
    null;
  elsif original_matches <> 1 then
    raise exception 'Expected one ambiguous owner-delete challenge predicate; found %', original_matches;
  else
    function_body := regexp_replace(function_body, original_pattern, fixed_clause, 'g');

    execute format(
      'create or replace function public.owner_delete_record(record_type text, record_key jsonb, reason text, challenge_id uuid)
       returns jsonb
       language plpgsql
       security definer
       set search_path = public, private, pg_temp
       as %L',
      function_body
    );
  end if;
end
$migration$;
