-- الحساب المعتمد في دفترة للمصروف غير الغذائي + تعلّم ربط التصنيف بالحساب
alter table public.expense_approvals add column if not exists acc integer;
drop function if exists public.decide_expense(bigint,text,text);
create or replace function public.decide_expense(p_id bigint, p_action text, p_note text default null, p_acc integer default null)
returns void language plpgsql security definer set search_path = public as $$
declare rl text := public.my_role(); em text; r public.expense_approvals; c text;
begin
  if rl not in ('admin','owner') then raise exception 'التعميد للمحاسب أو المالك بس'; end if;
  select * into r from public.expense_approvals where id = p_id for update;
  if not found then raise exception 'الطلب مش موجود'; end if;
  if p_action not in ('approve','reject','query') then raise exception 'عملية غير معروفة'; end if;
  if p_action in ('reject','query') and coalesce(trim(p_note),'') = '' then raise exception 'اكتب السبب أو السؤال'; end if;
  if p_action = 'approve' and p_acc is null then raise exception 'اختار حساب المصروف في دفترة'; end if;
  select email into em from public.profiles where id = auth.uid();
  update public.expense_approvals
     set status = case p_action when 'approve' then 'approved' when 'reject' then 'rejected' else 'query' end,
         acc = case when p_action = 'approve' then p_acc else acc end,
         note = p_note, decided_by = auth.uid(), decided_email = em, decided_at = now(), updated_at = now()
   where id = p_id;
  c := nullif(trim(r.snap->>'occ'), '');
  if p_action = 'approve' and c is not null then
    insert into public.settings (key, value) values ('exp_cat_acc', jsonb_build_object(c, p_acc))
    on conflict (key) do update set value = coalesce(public.settings.value, '{}'::jsonb) || jsonb_build_object(c, p_acc);
  end if;
  insert into public.audit_log (user_id, email, branch_id, action, detail)
  values (auth.uid(), em, r.branch_id, 'exp_' || p_action, jsonb_build_object('id', r.id, 'y', r.y, 'm', r.m, 'amount', r.amount, 'bn', r.snap->>'bn', 'note', p_note, 'acc', p_acc));
end $$;
revoke all on function public.decide_expense(bigint,text,text,integer) from public, anon;
grant execute on function public.decide_expense(bigint,text,text,integer) to authenticated;
