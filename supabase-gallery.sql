-- ============================================================
-- 图片库：Supabase 建表 / 权限脚本（可重复执行，幂等）
-- 在 Supabase → SQL Editor → New query 粘贴后点 Run
-- 功能：公共图片库，登录用户上传，每人当前最多 3 张，所有人可浏览
-- ============================================================

-- 权限判断函数（完整权限表见 supabase-permissions.sql；此处重复声明以便单独执行本脚本）
create or replace function public.is_site_owner()
returns boolean language plpgsql stable security definer set search_path = public, auth
as $$ begin
  return exists (select 1 from auth.users where id = auth.uid() and lower(coalesce(email, '')) = 'cyq142857@outlook.com');
end; $$;

create or replace function public.has_permission(p_permission text)
returns boolean language plpgsql stable security definer set search_path = public, auth
as $$ begin
  if auth.uid() is null then return false; end if;
  if public.is_site_owner() then return true; end if;
  return exists (select 1 from public.user_permissions where user_id = auth.uid() and permission = p_permission);
end; $$;

grant execute on function public.is_site_owner() to anon, authenticated;
grant execute on function public.has_permission(text) to anon, authenticated;

-- 1) 创建公开的 Storage 桶 gallery（用于存放图片文件）
insert into storage.buckets (id, name, public)
values ('gallery', 'gallery', true)
on conflict (id) do update set public = true;

-- 2) 图片记录表
create table if not exists public.gallery (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  nickname text,
  image_url text not null,
  storage_path text not null,
  created_at timestamptz not null default now()
);

create index if not exists gallery_user_idx on public.gallery (user_id);
create index if not exists gallery_created_idx on public.gallery (created_at desc);

-- 3) 数据库层限制：每人当前最多 3 张（删掉后可再传，防绕过前端）
create or replace function public.enforce_gallery_limit()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if (select count(*) from public.gallery where user_id = new.user_id) >= 3 then
    raise exception '每人最多上传 3 张图片，请先删除已有图片';
  end if;
  return new;
end;
$$;

drop trigger if exists gallery_limit on public.gallery;
create trigger gallery_limit
before insert on public.gallery
for each row execute function public.enforce_gallery_limit();

-- 4) 行级安全 RLS
alter table public.gallery enable row level security;

drop policy if exists gallery_select_all on public.gallery;
create policy gallery_select_all on public.gallery
  for select using (true);

drop policy if exists gallery_insert_own on public.gallery;
create policy gallery_insert_own on public.gallery
  for insert to authenticated with check (auth.uid() = user_id);

drop policy if exists gallery_delete_own on public.gallery;
create policy gallery_delete_own on public.gallery
  for delete to authenticated using (
    auth.uid() = user_id or public.has_permission('gallery_manager')
  );

-- 5) Storage 权限：文件路径约定为 {用户id}/{文件名}，第一段即 uid
drop policy if exists "gallery_public_read" on storage.objects;
create policy "gallery_public_read" on storage.objects
  for select using (bucket_id = 'gallery');

drop policy if exists "gallery_owner_insert" on storage.objects;
create policy "gallery_owner_insert" on storage.objects
  for insert to authenticated
  with check (bucket_id = 'gallery' and (storage.foldername(name))[1] = auth.uid()::text);

drop policy if exists "gallery_owner_delete" on storage.objects;
create policy "gallery_owner_delete" on storage.objects
  for delete to authenticated
  using (
    bucket_id = 'gallery'
    and (
      (storage.foldername(name))[1] = auth.uid()::text
      or public.has_permission('gallery_manager')
    )
  );

-- 6) 刷新 API 缓存，让前端立刻能看到新表/新桶
notify pgrst, 'reload schema';
