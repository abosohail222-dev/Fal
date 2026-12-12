-- admin-only reset of month data and advance requests (keeps employees, items, settings, users)
create or replace function public.reset_data()
returns jsonb language plpgsql security definer set search_path = public as $$
declare n_mo int; n_rq int; em text;
begin
  if public.my_role() is distinct from 'admin' then
    raise exception 'هذه العملية للمدير فقط' using errcode = '42501';
  end if;
  select email into em from public.profiles where id = auth.uid();
  delete from public.month_data; get diagnostics n_mo = row_count;
  delete from public.advance_requests; get diagnostics n_rq = row_count;
  insert into public.audit_log(user_id, email, branch_id, action, detail)
  values (auth.uid(), em, null, 'reset_data', jsonb_build_object('months', n_mo, 'advance_requests', n_rq));
  return jsonb_build_object('months', n_mo, 'advance_requests', n_rq);
end $$;
revoke all on function public.reset_data() from public, anon;
grant execute on function public.reset_data() to authenticated;
