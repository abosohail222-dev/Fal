grant usage on schema public to service_role;
grant select, update on public.profiles to service_role;
grant select, update on public.employees to service_role;
grant insert on public.audit_log to service_role;
