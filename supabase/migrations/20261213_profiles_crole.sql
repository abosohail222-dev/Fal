-- custom role id (settings key 'roles'); users with crole have role='manager' and page perms from S.perms['c_<id>']
alter table public.profiles add column if not exists crole text;
