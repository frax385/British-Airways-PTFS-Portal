do $migration$
declare
  function_body text;
  original_clause constant text := 'where challenge_id=owner_delete_record.challenge_id;';
  fixed_clause constant text := 'where private.owner_delete_challenges.challenge_id=owner_delete_record.challenge_id;';
begin
  select p.prosrc
    into function_body
    from pg_proc p
    where p.oid = 'public.owner_delete_record(text,jsonb,text,uuid)'::regprocedure;

  if function_body is null then
    raise exception 'public.owner_delete_record(text,jsonb,text,uuid) was not found';
  end if;

  if length(function_body) - length(replace(function_body, original_clause, '')) <> length(original_clause) then
    raise exception 'Expected exactly one ambiguous owner-delete challenge predicate';
  end if;

  function_body := replace(function_body, original_clause, fixed_clause);

  execute format(
    'create or replace function public.owner_delete_record(record_type text, record_key jsonb, reason text, challenge_id uuid)
     returns jsonb
     language plpgsql
     security definer
     set search_path = public, private, pg_temp
     as %L',
    function_body
  );
end
$migration$;
