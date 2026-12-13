-- employee transfers between branches (history + manager pending requests) and branch_names() for managers
alter table public.employees add column if not exists transfers jsonb not null default '[]'::jsonb;
-- emp_guard: non-admins keep approved history; may only add/remove pending ('st':'p') transfer entries
-- branch_names(): id, name, sort of all branches for admin/owner/manager (names only)
-- (full SQL applied via Supabase migration "employee_transfers")
