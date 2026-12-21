-- قائمة أصناف مشتركة بين كل الفروع
-- 1) حفظ القائمة لكل الفروع مرة واحدة (الأدمن ومسؤولي الفروع)
create or replace function public.save_items_all(p_items jsonb, p_ver integer)
returns integer
language plpgsql
security definer
set search_path to 'public'
as $$
declare cur int; nv int;
begin
  if coalesce(public.my_role(),'') not in ('admin','manager') then
    raise exception 'غير مسموح';
  end if;
  perform 1 from public.branch_items for update;
  select coalesce(max(version),0) into cur from public.branch_items;
  if p_ver <> cur then return null; end if;
  nv := cur + 1;
  insert into public.branch_items (branch_id, items, version)
  select b.id, p_items, nv from public.branches b
  on conflict (branch_id) do update
     set items = excluded.items, version = excluded.version;
  return nv;
end $$;

revoke all on function public.save_items_all(jsonb, integer) from public, anon;
grant execute on function public.save_items_all(jsonb, integer) to authenticated;

-- 2) نسخ قائمة جازان الحالية لكل الفروع (نفس أكواد الأصناف)
with src as (
  select bi.items from public.branch_items bi
  join public.branches b on b.id = bi.branch_id
  where b.name = 'فرع جازان'
), v as (select coalesce(max(version),0) + 1 nv from public.branch_items)
insert into public.branch_items (branch_id, items, version)
select b.id, (select items from src), (select nv from v) from public.branches b
on conflict (branch_id) do update set items = excluded.items, version = excluded.version;
