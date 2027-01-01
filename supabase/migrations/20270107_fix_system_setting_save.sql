do $$
declare
  function_signature regprocedure;
  function_definition text;
  broken_reference text := 'setting_value=set_system_setting.setting_value';
begin
  foreach function_signature in array array[
    'public.set_system_setting_before_inflight_menu(text,jsonb,text)'::regprocedure,
    'public.set_system_setting(text,jsonb,text)'::regprocedure
  ] loop
    function_definition := pg_get_functiondef(function_signature);
    if position(broken_reference in function_definition)>0 then
      function_definition := replace(function_definition,broken_reference,'setting_value=$2');
      execute function_definition;
    end if;
  end loop;
end;
$$;
