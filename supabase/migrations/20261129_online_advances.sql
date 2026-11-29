-- Fal Plus: online employee advances (طلبات السلف أونلاين)
-- 1) employee role + protected employees table (moved out of settings)
-- 2) advance_requests table, readable only by its employee / branch manager / admin / owner
-- 3) request_advance (employee, window days only, one open advance) and decide_advance (manager of branch / admin)

-- ---------- roles ----------
alter table public.profiles drop constraint if exists profiles_role_check;
alter table public.profiles add constraint profiles_role_check
  check (role = any (array['admin','manager','owner','employee']));
alter table public.profiles add column if not exists emp_id text;

-- ---------- employees ----------
create table if not exists public.employees (
  id         text primary key,
  branch_id  uuid references public.branches(id),
  name       text not null default '',
  title      text,
  hours      numeric,
  basic      numeric,
  start_ym   text,
  end_ym     text,
  code       text unique,
  user_id    uuid unique,
  sort       integer default 0,
  updated_at timestamptz not null default now()
);
alter table public.employees enable row level security;

create or replace function public.my_emp() returns text
language sql stable security definer set search_path = public as
$$ select emp_id from public.profiles where id = auth.uid() and role = 'employee' $$;

drop policy if exists emp_select on public.employees;
create policy emp_select on public.employees for select to authenticated
  using (public.my_role() in ('admin','owner')
         or (public.my_role() = 'manager' and branch_id = public.my_branch())
         or id = public.my_emp());
drop policy if exists emp_admin on public.employees;
create policy emp_admin on public.employees for all to authenticated
  using (public.my_role() = 'admin') with check (public.my_role() = 'admin');

-- move the roster that used to live in settings (salaries were readable by every role there)
insert into public.employees (id, branch_id, name, title, hours, basic, start_ym, end_ym, sort)
select e->>'id', b.id, coalesce(e->>'n',''), nullif(e->>'t',''),
       case when jsonb_typeof(e->'h')  = 'number' then (e->>'h')::numeric  end,
       case when jsonb_typeof(e->'bs') = 'number' then (e->>'bs')::numeric end,
       nullif(e->>'s',''), nullif(e->>'e',''), x.ord
from public.settings s
cross join lateral jsonb_array_elements(s.value) with ordinality as x(e, ord)
left join public.branches b on b.name = e->>'b'
where s.key = 'employees' and jsonb_typeof(s.value) = 'array' and coalesce(e->>'id','') <> ''
on conflict (id) do nothing;
delete from public.settings where key = 'employees';

-- settings are no longer readable by employees
drop policy if exists settings_select on public.settings;
create policy settings_select on public.settings for select to authenticated
  using (public.my_role() in ('admin','manager','owner'));

-- ---------- advance requests ----------
create table if not exists public.advance_requests (
  id            bigserial primary key,
  emp_id        text not null references public.employees(id),
  branch_id     uuid not null references public.branches(id),
  amount        numeric not null check (amount > 0),
  ty            text not null check (ty in ('m','i')),
  k             integer,
  sd            text,
  reason        text,
  consent_at    timestamptz not null default now(),
  status        text not null default 'pending' check (status in ('pending','approved','rejected','cancelled')),
  decided_by    uuid,
  decided_email text,
  decided_at    timestamptz,
  note          text,
  y             integer,
  m             integer,
  created_at    timestamptz not null default now(),
  created_by    uuid default auth.uid()
);
alter table public.advance_requests enable row level security;
drop policy if exists advreq_select on public.advance_requests;
create policy advreq_select on public.advance_requests for select to authenticated
  using (public.my_role() in ('admin','owner')
         or (public.my_role() = 'manager' and branch_id = public.my_branch())
         or emp_id = public.my_emp());
-- no insert/update/delete policies: changes only through the functions below

create or replace function public.adv_window() returns jsonb
language sql stable security definer set search_path = public as
$$ select coalesce((select value from public.settings where key = 'adv_window'), '{"from":14,"to":16}'::jsonb) $$;

-- remaining (not yet deducted) advance balance of one employee, as of payrolls closed before the current month
create or replace function public.emp_open_adv(p_emp text) returns numeric
language plpgsql stable security definer set search_path = public as $$
declare
  nr  timestamp := now() at time zone 'Asia/Riyadh';
  cur int := extract(year from nr)::int * 12 + extract(month from nr)::int - 1;
  r record; a jsonb; iss int; st int; n int; amt numeric; j int; tot numeric := 0;
begin
  for r in select y, m, data from public.month_data where data ? 'adv' loop
    for a in select value from jsonb_array_elements(r.data->'adv') loop
      if a->>'e' is distinct from p_emp then continue; end if;
      amt := case when jsonb_typeof(a->'a') = 'number' then (a->>'a')::numeric
                  when (a->>'a') ~ '^[0-9.]+$' then (a->>'a')::numeric else 0 end;
      if amt <= 0 then continue; end if;
      iss := r.y * 12 + r.m;
      if a->>'ty' = 'i' then
        n := greatest(1, coalesce(case when (a->>'k') ~ '^[0-9.]+$' then round((a->>'k')::numeric)::int end, 1));
        if (a->>'sd') ~ '^\d{4}-\d{2}$' then
          st := split_part(a->>'sd','-',1)::int * 12 + split_part(a->>'sd','-',2)::int - 1;
        else st := iss + 1; end if;
      else n := 1; st := iss; end if;
      j := greatest(0, least(cur - 1, st + n - 1) - st + 1);
      tot := tot + greatest(0, amt - amt * j / n);
    end loop;
  end loop;
  return round(tot, 2);
end $$;
revoke execute on function public.emp_open_adv(text) from public, anon, authenticated;

create or replace function public.request_advance(p_amount numeric, p_ty text, p_k integer, p_sd text, p_reason text, p_consent boolean)
returns bigint language plpgsql security definer set search_path = public as $$
declare
  e public.employees; w jsonb; d int; nr timestamp := now() at time zone 'Asia/Riyadh'; nid bigint; em text;
begin
  if public.my_role() is distinct from 'employee' then raise exception 'طلب السلفة من حساب الموظف بس'; end if;
  select * into e from public.employees where id = public.my_emp();
  if not found then raise exception 'حسابك مش مربوط بموظف، كلّم المدير'; end if;
  if e.end_ym is not null and e.end_ym < to_char(nr, 'YYYY-MM') then raise exception 'حسابك غير نشط'; end if;
  w := public.adv_window(); d := extract(day from nr)::int;
  if d < (w->>'from')::int or d > (w->>'to')::int then
    raise exception 'طلبات السلف بتتقدم من يوم % لحد يوم % في الشهر', w->>'from', w->>'to';
  end if;
  if not coalesce(p_consent, false) then raise exception 'لازم توافق على طريقة الخصم من الراتب'; end if;
  if p_amount is null or p_amount <= 0 then raise exception 'المبلغ غير صحيح'; end if;
  if p_ty not in ('m','i') then raise exception 'نوع السلفة غير صحيح'; end if;
  if p_ty = 'i' and (p_k is null or p_k < 2 or p_k > 24) then raise exception 'عدد الأقساط من 2 لـ 24'; end if;
  if p_ty = 'i' and (p_sd is null or p_sd !~ '^\d{4}-\d{2}$' or p_sd < to_char(nr, 'YYYY-MM')) then
    raise exception 'اختار أول شهر خصم صحيح';
  end if;
  if exists (select 1 from public.advance_requests where emp_id = e.id and status = 'pending') then
    raise exception 'عندك طلب سلفة لسه بيتراجع';
  end if;
  if public.emp_open_adv(e.id) > 0.005 then raise exception 'عندك سلفة مفتوحة لسه ماتسددتش'; end if;
  insert into public.advance_requests (emp_id, branch_id, amount, ty, k, sd, reason, y, m)
  values (e.id, e.branch_id, round(p_amount, 2), p_ty,
          case when p_ty = 'i' then p_k end, case when p_ty = 'i' then p_sd end,
          left(coalesce(p_reason, ''), 300), extract(year from nr)::int, extract(month from nr)::int - 1)
  returning id into nid;
  select email into em from public.profiles where id = auth.uid();
  insert into public.audit_log (user_id, email, branch_id, action, detail)
  values (auth.uid(), em, e.branch_id, 'adv_request', jsonb_build_object('id', nid, 'amount', p_amount, 'emp', e.name));
  return nid;
end $$;

create or replace function public.decide_advance(p_id bigint, p_action text, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
declare
  r public.advance_requests; rl text := public.my_role(); em text; md public.month_data; ent jsonb; arr jsonb;
  dt date := (now() at time zone 'Asia/Riyadh')::date; yy int; mm int;
begin
  select * into r from public.advance_requests where id = p_id for update;
  if not found then raise exception 'الطلب مش موجود'; end if;
  if not (rl = 'admin' or (rl = 'manager' and r.branch_id = public.my_branch())) then raise exception 'غير مصرّح'; end if;
  select email into em from public.profiles where id = auth.uid();

  if p_action in ('approve','reject') and r.status <> 'pending' then raise exception 'الطلب اتراجع قبل كده'; end if;

  if p_action = 'approve' then
    yy := extract(year from dt)::int; mm := extract(month from dt)::int - 1;
    select * into md from public.month_data where branch_id = r.branch_id and y = yy and m = mm for update;
    if found and jsonb_typeof(md.data->'lk') = 'object' then
      raise exception 'شهر % مقفول، افتحه الأول', to_char(dt, 'YYYY-MM');
    end if;
    ent := jsonb_build_object('e', r.emp_id, 'ty', r.ty, 'a', r.amount, 'd', to_char(dt, 'YYYY-MM-DD'),
             'k', coalesce(r.k::text, ''), 'sd', coalesce(r.sd, ''),
             'x', 'طلب أونلاين #' || r.id || case when coalesce(r.reason,'') <> '' then ' — ' || r.reason else '' end,
             'rq', r.id);
    if found then
      update public.month_data
         set data = jsonb_set(data, '{adv}', coalesce(data->'adv', '[]'::jsonb) || jsonb_build_array(ent)),
             version = version + 1
       where branch_id = r.branch_id and y = yy and m = mm;
    else
      insert into public.month_data (branch_id, y, m, data)
      values (r.branch_id, yy, mm, jsonb_build_object('adv', jsonb_build_array(ent)));
    end if;
    update public.advance_requests
       set status = 'approved', decided_by = auth.uid(), decided_email = em, decided_at = now(), note = p_note, y = yy, m = mm
     where id = p_id;

  elsif p_action = 'reject' then
    update public.advance_requests
       set status = 'rejected', decided_by = auth.uid(), decided_email = em, decided_at = now(), note = p_note
     where id = p_id;

  elsif p_action = 'cancel' then
    if rl <> 'admin' then raise exception 'الإلغاء للمدير بس'; end if;
    if r.status = 'approved' then
      select * into md from public.month_data where branch_id = r.branch_id and y = r.y and m = r.m for update;
      if found then
        if jsonb_typeof(md.data->'lk') = 'object' then raise exception 'شهر السلفة مقفول، افتحه الأول'; end if;
        select coalesce(jsonb_agg(x), '[]'::jsonb) into arr
          from jsonb_array_elements(coalesce(md.data->'adv', '[]'::jsonb)) x
         where (x->>'rq') is distinct from r.id::text;
        update public.month_data set data = jsonb_set(data, '{adv}', arr), version = version + 1
         where branch_id = r.branch_id and y = r.y and m = r.m;
      end if;
    elsif r.status <> 'pending' then
      raise exception 'الطلب ده مينفعش يتلغي';
    end if;
    update public.advance_requests
       set status = 'cancelled', decided_by = auth.uid(), decided_email = em, decided_at = now(), note = p_note
     where id = p_id;
  else
    raise exception 'عملية غير معروفة';
  end if;

  insert into public.audit_log (user_id, email, branch_id, action, detail)
  values (auth.uid(), em, r.branch_id, 'adv_' || p_action,
          jsonb_build_object('id', r.id, 'emp', r.emp_id, 'amount', r.amount, 'note', p_note));
end $$;

-- employee home screen data (own data only)
create or replace function public.emp_home() returns jsonb
language plpgsql stable security definer set search_path = public as $$
declare e public.employees;
begin
  select * into e from public.employees where id = public.my_emp();
  if not found then return null; end if;
  return jsonb_build_object(
    'emp', jsonb_build_object('id', e.id, 'name', e.name, 'title', e.title,
                              'branch', (select name from public.branches where id = e.branch_id)),
    'window', public.adv_window(),
    'today', to_char(now() at time zone 'Asia/Riyadh', 'YYYY-MM-DD'),
    'open', public.emp_open_adv(e.id),
    'reqs', (select coalesce(jsonb_agg(jsonb_build_object('id', a.id, 'amount', a.amount, 'ty', a.ty, 'k', a.k, 'sd', a.sd,
                     'reason', a.reason, 'status', a.status, 'note', a.note, 'created_at', a.created_at, 'decided_at', a.decided_at)
                     order by a.id desc), '[]'::jsonb)
             from public.advance_requests a where a.emp_id = e.id),
    'advs', (select coalesce(jsonb_agg(x || jsonb_build_object('y', md.y, 'm', md.m)), '[]'::jsonb)
             from public.month_data md, jsonb_array_elements(coalesce(md.data->'adv', '[]'::jsonb)) x
             where x->>'e' = e.id)
  );
end $$;

revoke execute on function public.request_advance(numeric, text, integer, text, text, boolean) from public, anon;
revoke execute on function public.decide_advance(bigint, text, text) from public, anon;
revoke execute on function public.emp_home() from public, anon;
grant execute on function public.request_advance(numeric, text, integer, text, text, boolean) to authenticated;
grant execute on function public.decide_advance(bigint, text, text) to authenticated;
grant execute on function public.emp_home() to authenticated;

-- table privileges (row access is still limited by the RLS policies above)
grant select, insert, update, delete on public.employees to authenticated;
grant select on public.advance_requests to authenticated;
revoke all on public.employees from anon;
revoke all on public.advance_requests from anon;
revoke execute on function public.adv_window() from public, anon;
revoke execute on function public.my_emp() from public, anon;
grant execute on function public.adv_window() to authenticated;
grant execute on function public.my_emp() to authenticated;
