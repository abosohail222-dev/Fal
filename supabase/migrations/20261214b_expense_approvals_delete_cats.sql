-- مسح طلب التعميد مع مسح المصروف + حفظ التصنيفات الجديدة في القائمة (settings.exp_cats)
create or replace function public.delete_expense(p_id bigint)
returns void language plpgsql security definer set search_path = public as $$
declare rl text := public.my_role(); em text; r public.expense_approvals;
begin
  select * into r from public.expense_approvals where id = p_id for update;
  if not found then return; end if;
  if not (rl = 'admin' or (rl = 'manager' and r.branch_id = public.my_branch())) then raise exception 'غير مصرّح'; end if;
  select email into em from public.profiles where id = auth.uid();
  delete from public.expense_approvals where id = p_id;
  insert into public.audit_log (user_id, email, branch_id, action, detail)
  values (auth.uid(), em, r.branch_id, 'exp_delete', jsonb_build_object('id', r.id, 'y', r.y, 'm', r.m, 'amount', r.amount, 'bn', r.snap->>'bn', 'status', r.status));
end $$;
revoke all on function public.delete_expense(bigint) from public, anon;
grant execute on function public.delete_expense(bigint) to authenticated;

create or replace function public.exp_cat_add() returns trigger
language plpgsql security definer set search_path = public as $$
declare c text := nullif(trim(new.snap->>'occ'), '');
begin
  if c is null or c = '—' then return new; end if;
  insert into public.settings (key, value) values ('exp_cats', jsonb_build_array(c))
  on conflict (key) do update
     set value = case when public.settings.value @> jsonb_build_array(c) then public.settings.value
                      else coalesce(public.settings.value, '[]'::jsonb) || jsonb_build_array(c) end;
  return new;
end $$;
drop trigger if exists exp_cat_add on public.expense_approvals;
create trigger exp_cat_add after insert or update of snap on public.expense_approvals
  for each row execute function public.exp_cat_add();
