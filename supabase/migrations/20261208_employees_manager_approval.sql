-- بيانات الموظفين: مسؤول الفرع يضيف ويعدّل موظفين فرعه، وتعديلاته بتستنى اعتماد المدير قبل ما تدخل المسير
-- + تاريخ بداية العمل ورصيد الإجازة السنوية
alter table public.employees add column if not exists start_date date;
alter table public.employees add column if not exists leave_taken numeric not null default 0;
alter table public.employees add column if not exists approved jsonb;   -- آخر نسخة اعتمدها المدير (المسير بيمشي عليها)
alter table public.employees add column if not exists del_req boolean not null default false; -- المسؤول حذفه ومستني الاعتماد

-- الموظفين الحاليين يعتبروا معتمدين زي ما هم
update public.employees set approved = jsonb_build_object(
  'n', coalesce(name,''), 't', coalesce(title,''), 'bid', coalesce(branch_id::text,''),
  'h', coalesce(hours::text,''), 'bs', coalesce(basic::text,''), 'sd', coalesce(start_date::text,''),
  's', coalesce(start_ym,''), 'e', coalesce(end_ym,''))
 where approved is null;

-- مسؤول الفرع: يضيف ويعدّل موظفين فرعه بس (الحذف الفعلي للمدير)
drop policy if exists emp_mgr_ins on public.employees;
drop policy if exists emp_mgr_upd on public.employees;
create policy emp_mgr_ins on public.employees for insert to authenticated
  with check (public.my_role() = 'manager' and branch_id = public.my_branch());
create policy emp_mgr_upd on public.employees for update to authenticated
  using (public.my_role() = 'manager' and branch_id = public.my_branch())
  with check (public.my_role() = 'manager' and branch_id = public.my_branch());

-- غير المدير مايقدرش يغيّر الاعتماد ولا الكود ولا حساب الموظف
create or replace function public.emp_guard() returns trigger
 language plpgsql security definer set search_path to 'public' as $$
begin
  if public.my_role() is distinct from 'admin' then
    if tg_op = 'INSERT' then
      new.approved := null; new.code := null; new.user_id := null;
    else
      new.approved := old.approved; new.code := old.code; new.user_id := old.user_id;
    end if;
  end if;
  new.updated_at := now();
  return new;
end $$;
revoke all on function public.emp_guard() from public, anon, authenticated;
drop trigger if exists emp_guard_trg on public.employees;
create trigger emp_guard_trg before insert or update on public.employees for each row execute function public.emp_guard();
