-- company data page (admin only): table + private storage bucket
create table if not exists public.company_docs (
  id uuid primary key default gen_random_uuid(),
  kind text not null check (kind in ('info','bank','doc')),
  data jsonb not null default '{}'::jsonb,
  files jsonb not null default '[]'::jsonb,
  sort int not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
alter table public.company_docs enable row level security;
create policy company_docs_admin on public.company_docs for all using (public.my_role() = 'admin') with check (public.my_role() = 'admin');
grant select, insert, update, delete on public.company_docs to authenticated;
insert into storage.buckets (id, name, public) values ('company-docs','company-docs', false) on conflict (id) do nothing;
create policy cdoc_select on storage.objects for select using (bucket_id = 'company-docs' and public.my_role() = 'admin');
create policy cdoc_insert on storage.objects for insert with check (bucket_id = 'company-docs' and public.my_role() = 'admin');
create policy cdoc_update on storage.objects for update using (bucket_id = 'company-docs' and public.my_role() = 'admin');
create policy cdoc_delete on storage.objects for delete using (bucket_id = 'company-docs' and public.my_role() = 'admin');
