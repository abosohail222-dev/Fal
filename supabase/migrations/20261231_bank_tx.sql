-- حركات البنوك (كشف الحساب) — للأدمن بس
create table if not exists public.bank_tx (
  id bigserial primary key,
  bank text not null check (bank in ('jz','ev','ln')),
  d date not null,
  det text, dsc text, ref text, note text,
  debit numeric(14,2) not null default 0,
  credit numeric(14,2) not null default 0,
  bal numeric(14,2),
  cls text, acc text, memo text, br text,
  extra jsonb not null default '{}'::jsonb,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now(),
  created_by uuid default auth.uid()
);
create unique index if not exists bank_tx_uniq on public.bank_tx (bank, d, coalesce(ref,''), coalesce(dsc,''), debit, credit, coalesce(bal,0));
create index if not exists bank_tx_bank_d on public.bank_tx (bank, d);
alter table public.bank_tx enable row level security;
drop policy if exists bank_tx_admin on public.bank_tx;
create policy bank_tx_admin on public.bank_tx for all
  using (public.my_role() = 'admin') with check (public.my_role() = 'admin');
revoke all on public.bank_tx from anon;
grant select, insert, update, delete on public.bank_tx to authenticated;
grant usage, select on sequence public.bank_tx_id_seq to authenticated;
