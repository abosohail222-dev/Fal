-- دفتر البنك: للأدمن بس (أرصدة، حركات، مصدر دفع الرواتب)
create table if not exists public.bank_book (
  id int primary key default 1 check (id = 1),
  data jsonb not null default '{}'::jsonb,
  version int not null default 1,
  updated_at timestamptz not null default now(),
  updated_by uuid default auth.uid()
);
alter table public.bank_book enable row level security;
drop policy if exists bank_admin on public.bank_book;
create policy bank_admin on public.bank_book for all
  using (public.my_role() = 'admin') with check (public.my_role() = 'admin');
revoke all on public.bank_book from anon;
grant select, insert, update on public.bank_book to authenticated;
insert into public.bank_book (id, data) values (1, '{}'::jsonb) on conflict (id) do nothing;

create or replace function public.save_bank(p_data jsonb, p_ver int)
returns int language plpgsql set search_path to 'public' as $$
declare nv int;
begin
  if coalesce(public.my_role(),'') <> 'admin' then raise exception 'غير مسموح'; end if;
  update public.bank_book set data = p_data, version = version + 1, updated_at = now(), updated_by = auth.uid()
   where id = 1 and version = p_ver returning version into nv;
  return nv;
end $$;
revoke all on function public.save_bank(jsonb, int) from public, anon;
grant execute on function public.save_bank(jsonb, int) to authenticated;
