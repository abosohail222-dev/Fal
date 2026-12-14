-- Fal Plus: تعميد المصروفات غير الغذائية
-- الفرع يطلب التعميد لسطر مصروف (month_data.inv[*].id)، والمحاسب (admin) أو المالك (owner) يعمّد / يرفض / يطلب استيضاح.
create table if not exists public.expense_approvals (
  id            bigserial primary key,
  branch_id     uuid not null references public.branches(id),
  y             integer not null,
  m             integer not null,
  inv_id        text not null,
  amount        numeric not null default 0,
  snap          jsonb not null default '{}'::jsonb,
  status        text not null default 'pending' check (status in ('pending','approved','rejected','query')),
  reply         text,
  note          text,
  decided_by    uuid,
  decided_email text,
  decided_at    timestamptz,
  created_by    uuid default auth.uid(),
  created_email text,
  created_at    timestamptz not null default now(),
  updated_at    timestamptz not null default now(),
  unique (branch_id, y, m, inv_id)
);
alter table public.expense_approvals enable row level security;

drop policy if exists exa_select on public.expense_approvals;
create policy exa_select on public.expense_approvals for select to authenticated
  using (public.my_role() in ('admin','owner')
         or (public.my_role() = 'manager' and branch_id = public.my_branch()));
-- لا insert/update/delete مباشر: كله من خلال الدوال تحت
grant select on public.expense_approvals to authenticated;
grant all on public.expense_approvals to service_role;
grant usage, select on sequence public.expense_approvals_id_seq to service_role;

-- طلب / إعادة طلب تعميد (المدير أو مسؤول الفرع نفسه)
create or replace function public.request_expense(p_branch uuid, p_y int, p_m int, p_inv text,
  p_amount numeric, p_snap jsonb, p_reply text default null)
returns bigint language plpgsql security definer set search_path = public as $$
declare rl text := public.my_role(); em text; rid bigint;
begin
  if not (rl = 'admin' or (rl = 'manager' and p_branch = public.my_branch())) then raise exception 'غير مصرّح'; end if;
  if coalesce(p_inv,'') = '' then raise exception 'سطر المصروف مش محدد'; end if;
  select email into em from public.profiles where id = auth.uid();
  insert into public.expense_approvals (branch_id, y, m, inv_id, amount, snap, reply, created_by, created_email)
  values (p_branch, p_y, p_m, p_inv, coalesce(p_amount,0), coalesce(p_snap,'{}'::jsonb), p_reply, auth.uid(), em)
  on conflict (branch_id, y, m, inv_id) do update
     set amount = excluded.amount, snap = excluded.snap, reply = excluded.reply,
         status = 'pending', note = case when expense_approvals.status = 'query' then expense_approvals.note else null end,
         decided_by = null, decided_email = null, decided_at = null,
         created_by = excluded.created_by, created_email = excluded.created_email, updated_at = now()
  returning id into rid;
  insert into public.audit_log (user_id, email, branch_id, action, detail)
  values (auth.uid(), em, p_branch, 'exp_request', jsonb_build_object('id', rid, 'y', p_y, 'm', p_m, 'amount', p_amount, 'bn', p_snap->>'bn'));
  return rid;
end $$;

-- قرار التعميد (المحاسب أو المالك)
create or replace function public.decide_expense(p_id bigint, p_action text, p_note text default null)
returns void language plpgsql security definer set search_path = public as $$
declare rl text := public.my_role(); em text; r public.expense_approvals;
begin
  if rl not in ('admin','owner') then raise exception 'التعميد للمحاسب أو المالك بس'; end if;
  select * into r from public.expense_approvals where id = p_id for update;
  if not found then raise exception 'الطلب مش موجود'; end if;
  if p_action not in ('approve','reject','query') then raise exception 'عملية غير معروفة'; end if;
  if p_action in ('reject','query') and coalesce(trim(p_note),'') = '' then raise exception 'اكتب السبب أو السؤال'; end if;
  select email into em from public.profiles where id = auth.uid();
  update public.expense_approvals
     set status = case p_action when 'approve' then 'approved' when 'reject' then 'rejected' else 'query' end,
         note = p_note, decided_by = auth.uid(), decided_email = em, decided_at = now(), updated_at = now()
   where id = p_id;
  insert into public.audit_log (user_id, email, branch_id, action, detail)
  values (auth.uid(), em, r.branch_id, 'exp_' || p_action, jsonb_build_object('id', r.id, 'y', r.y, 'm', r.m, 'amount', r.amount, 'bn', r.snap->>'bn', 'note', p_note));
end $$;

revoke all on function public.request_expense(uuid,int,int,text,numeric,jsonb,text) from public, anon;
revoke all on function public.decide_expense(bigint,text,text) from public, anon;
grant execute on function public.request_expense(uuid,int,int,text,numeric,jsonb,text) to authenticated;
grant execute on function public.decide_expense(bigint,text,text) to authenticated;
