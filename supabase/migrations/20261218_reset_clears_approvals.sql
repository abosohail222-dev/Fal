-- التصفير يمسح طلبات التعميد كمان (الموظفين والمستخدمين وبيانات المنشأة والإعدادات بتفضل)
create or replace function public.reset_data()
returns jsonb language plpgsql security definer set search_path = public as $$
declare n_mo int; n_rq int; n_ea int; em text;
begin
  if public.my_role() is distinct from 'admin' then
    raise exception 'هذه العملية للمدير فقط' using errcode = '42501';
  end if;
  select email into em from public.profiles where id = auth.uid();
  delete from public.month_data where true; get diagnostics n_mo = row_count;
  delete from public.advance_requests where true; get diagnostics n_rq = row_count;
  delete from public.expense_approvals where true; get diagnostics n_ea = row_count;
  insert into public.audit_log(user_id, email, branch_id, action, detail)
  values (auth.uid(), em, null, 'reset_data', jsonb_build_object('months', n_mo, 'advance_requests', n_rq, 'expense_approvals', n_ea));
  return jsonb_build_object('months', n_mo, 'advance_requests', n_rq, 'expense_approvals', n_ea);
end $$;
