-- fix: non-admin upsert (INSERT ... ON CONFLICT) wiped pending transfer requests in the BEFORE INSERT path.
-- now non-admins may send pending ('st':'p') transfer entries on both INSERT and UPDATE; approved history stays admin-only.
create or replace function public.emp_guard()
returns trigger language plpgsql security definer set search_path to 'public' as $function$
declare pend jsonb;
begin
  if public.my_role() is distinct from 'admin' then
    pend := coalesce((select jsonb_agg(x) from jsonb_array_elements(coalesce(new.transfers,'[]'::jsonb)) x where x->>'st' = 'p'), '[]'::jsonb);
    if tg_op = 'INSERT' then
      new.approved := null; new.code := null; new.user_id := null;
      new.transfers := pend;
    else
      new.approved := old.approved; new.code := old.code; new.user_id := old.user_id;
      new.transfers := coalesce((select jsonb_agg(x) from jsonb_array_elements(coalesce(old.transfers,'[]'::jsonb)) x where coalesce(x->>'st','') <> 'p'), '[]'::jsonb) || pend;
    end if;
  end if;
  new.updated_at := now();
  return new;
end $function$;
