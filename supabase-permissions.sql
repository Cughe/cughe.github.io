-- ============================================================
-- 权限系统 + 首页内容编辑（可重复执行，幂等）
-- 在 Supabase → SQL Editor → New query 粘贴后点 Run
-- 依赖：先执行 supabase-profiles.sql / supabase-uid.sql / supabase-submissions.sql
--       / supabase-level.sql / supabase-gallery.sql / supabase-public.sql
--
-- 设计：默认所有人可浏览全站；权限只控制额外操作。
-- 权限项：
--   home_editor      编辑首页公告 / 导航文案
--   article_reviewer 审核文章投稿
--   title_reviewer   审核称号申请
--   gallery_manager  管理（下架）他人图片
-- 站长邮箱 cyq142857@outlook.com 自动拥有全部权限。
-- ============================================================

-- ========== 1. 权限表 ==========
create table if not exists public.user_permissions (
  user_id uuid not null references auth.users(id) on delete cascade,
  permission text not null check (permission in ('home_editor', 'article_reviewer', 'title_reviewer', 'gallery_manager', 'qm_editor')),
  granted_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now(),
  primary key (user_id, permission)
);

-- 已存在的权限表升级：允许 qm_editor
alter table public.user_permissions drop constraint if exists user_permissions_permission_check;
alter table public.user_permissions add constraint user_permissions_permission_check
  check (permission in ('home_editor', 'article_reviewer', 'title_reviewer', 'gallery_manager', 'qm_editor'));

alter table public.user_permissions enable row level security;

drop policy if exists user_permissions_select_own on public.user_permissions;
create policy user_permissions_select_own on public.user_permissions
  for select to authenticated using (auth.uid() = user_id);

-- ========== 2. 通用判断函数 ==========
create or replace function public.is_site_owner()
returns boolean
language plpgsql
stable
security definer
set search_path = public, auth
as $$
begin
  return exists (
    select 1 from auth.users
    where id = auth.uid()
      and lower(coalesce(email, '')) = 'cyq142857@outlook.com'
  );
end;
$$;

create or replace function public.has_permission(p_permission text)
returns boolean
language plpgsql
stable
security definer
set search_path = public, auth
as $$
begin
  if auth.uid() is null then return false; end if;
  if public.is_site_owner() then return true; end if;
  return exists (
    select 1 from public.user_permissions
    where user_id = auth.uid() and permission = p_permission
  );
end;
$$;

create or replace function public.my_permissions()
returns text[]
language plpgsql
stable
security definer
set search_path = public, auth
as $$
declare
  v_perms text[];
begin
  if public.is_site_owner() then
    return array['home_editor', 'article_reviewer', 'title_reviewer', 'gallery_manager']::text[];
  end if;
  select coalesce(array_agg(permission), '{}'::text[])
    into v_perms
    from public.user_permissions
   where user_id = auth.uid();
  return v_perms;
end;
$$;

grant execute on function public.is_site_owner() to anon, authenticated;
grant execute on function public.has_permission(text) to anon, authenticated;
grant execute on function public.my_permissions() to authenticated;

-- ========== 3. 站长管理 RPC ==========
create or replace function public.admin_search_users(q text)
returns table (id uuid, uid bigint, nickname text, email text, avatar_url text)
language plpgsql
security definer
set search_path = public, auth
as $$
begin
  if not public.is_site_owner() then raise exception '无权限'; end if;
  return query
    select p.id::uuid, p.uid::bigint, p.nickname::text, u.email::text, p.avatar_url::text
    from public.profiles p
    join auth.users u on u.id = p.id
    where q is null or q = ''
       or p.nickname ilike '%' || q || '%'
       or u.email ilike '%' || q || '%'
       or (p.uid is not null and p.uid::text like '%' || q || '%')
    order by p.uid asc nulls last
    limit 100;
end;
$$;

create or replace function public.admin_list_permissions()
returns table (user_id uuid, nickname text, email text, permission text, created_at timestamptz)
language plpgsql
security definer
set search_path = public, auth
as $$
begin
  if not public.is_site_owner() then raise exception '无权限'; end if;
  return query
    select up.user_id::uuid, p.nickname::text, u.email::text,
           up.permission::text, up.created_at::timestamptz
    from public.user_permissions up
    left join public.profiles p on p.id = up.user_id
    left join auth.users u on u.id = up.user_id
    order by up.created_at desc;
end;
$$;

create or replace function public.admin_set_permission(
  p_user_id uuid,
  p_permission text,
  p_enabled boolean
)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
begin
  if not public.is_site_owner() then raise exception '无权限'; end if;
  if p_user_id is null then raise exception '用户不存在'; end if;
  if p_permission not in ('home_editor', 'article_reviewer', 'title_reviewer', 'gallery_manager', 'qm_editor') then
    raise exception '未知权限';
  end if;

  if p_enabled then
    insert into public.user_permissions (user_id, permission, granted_by)
    values (p_user_id, p_permission, auth.uid())
    on conflict (user_id, permission) do nothing;
  else
    delete from public.user_permissions
    where user_id = p_user_id and permission = p_permission;
  end if;
end;
$$;

grant execute on function public.admin_search_users(text) to authenticated;
grant execute on function public.admin_list_permissions() to authenticated;
grant execute on function public.admin_set_permission(uuid, text, boolean) to authenticated;

-- ========== 4. 首页可编辑内容 ==========
create table if not exists public.home_content (
  id text primary key default 'main',
  notice text not null default '',
  nav jsonb not null default '[
    {"title":"阅读","links":[{"text":"文章广场","href":"article.html"},{"text":"合作书","href":"合作书.html"}]},
    {"title":"作品","links":[{"text":"Ocean 之事","href":"ocean.html"},{"text":"图片库","href":"gallery.html"}]},
    {"title":"社区","links":[{"text":"用户目录 / 排行榜","href":"users.html"}]}
  ]'::jsonb,
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now()
);

insert into public.home_content (id) values ('main') on conflict (id) do nothing;

alter table public.home_content enable row level security;

drop policy if exists home_content_read on public.home_content;
create policy home_content_read on public.home_content
  for select to anon, authenticated using (true);

create or replace function public.update_home_content(p_notice text, p_nav jsonb)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
begin
  if not public.has_permission('home_editor') then raise exception '无首页编辑权限'; end if;
  if jsonb_typeof(p_nav) is distinct from 'array' then raise exception '导航格式错误'; end if;

  update public.home_content
     set notice = coalesce(p_notice, ''),
         nav = p_nav,
         updated_by = auth.uid(),
         updated_at = now()
   where id = 'main';
end;
$$;

grant execute on function public.update_home_content(text, jsonb) to authenticated;

-- ========== 5. 把现有审核 / 管理入口改成支持权限 ==========

-- 5.1 投稿审核
drop policy if exists "submissions_select_admin" on public.submissions;
create policy "submissions_select_admin" on public.submissions
  for select to authenticated
  using (public.has_permission('article_reviewer'));

drop policy if exists "submissions_update_admin" on public.submissions;
create policy "submissions_update_admin" on public.submissions
  for update to authenticated
  using (public.has_permission('article_reviewer'))
  with check (public.has_permission('article_reviewer'));

-- 5.2 称号申请列表
drop policy if exists title_requests_select on public.title_requests;
create policy title_requests_select on public.title_requests
  for select to authenticated using (
    auth.uid() = user_id or public.has_permission('title_reviewer')
  );

create or replace function public.approve_title(p_id uuid, p_approve boolean)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_uid uuid;
  v_title text;
begin
  if not public.has_permission('title_reviewer') then raise exception '无审核权限'; end if;

  select user_id, title into v_uid, v_title
    from public.title_requests where id = p_id and status = 'pending';
  if v_uid is null then raise exception '申请不存在或已处理'; end if;

  update public.title_requests
     set status = case when p_approve then 'approved' else 'rejected' end,
         reviewed_at = now()
   where id = p_id;

  if p_approve then
    update public.profiles
       set title = v_title, title_updated_at = now()
     where id = v_uid;
  end if;
end;
$$;

grant execute on function public.approve_title(uuid, boolean) to authenticated;

-- 5.3 图片库管理（可下架他人图片）
drop policy if exists gallery_delete_own on public.gallery;
create policy gallery_delete_own on public.gallery
  for delete to authenticated using (
    auth.uid() = user_id or public.has_permission('gallery_manager')
  );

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

-- ========== 6. 刷新缓存 ==========
notify pgrst, 'reload schema';

-- 说明：
-- - 权限只控制额外操作，不影响任何页面的默认访问。
-- - 站长邮箱自动拥有全部权限；撤销时只需撤销 user_permissions 里的行。
-- - 首页内容若为空或使用旧数据，前端会保留静态默认导航，不会空白。
