-- 在 Supabase 后台 → SQL Editor → New query 中粘贴执行
-- 投稿系统：submissions 表 + 行级安全（RLS）
-- 本脚本可重复执行（幂等）
-- 审核权限现在支持：站长邮箱 或 被授予 article_reviewer 权限的用户。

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

-- ========== 1. 建表 ==========
create table if not exists public.submissions (
  id uuid primary key default gen_random_uuid(),
  title text not null,
  category text default '投稿',
  summary text,
  content text not null,
  author_name text,
  author_email text,
  user_id uuid references auth.users(id) on delete set null,
  status text not null default 'pending' check (status in ('pending', 'approved', 'rejected')),
  created_at timestamptz default now(),
  reviewed_at timestamptz
);

-- ========== 2. 开启行级安全 ==========
alter table public.submissions enable row level security;

-- ========== 3. 策略（先删后建，可重复执行） ==========

-- 3.1 所有人（含匿名）可投稿，但只能插入 pending 状态
drop policy if exists "submissions_insert_pending" on public.submissions;
create policy "submissions_insert_pending"
  on public.submissions for insert
  to anon, authenticated
  with check (status = 'pending');

-- 3.2 所有人可读已通过的稿件（文章广场 / 全文页匿名访问）
drop policy if exists "submissions_select_approved" on public.submissions;
create policy "submissions_select_approved"
  on public.submissions for select
  using (status = 'approved');

-- 3.3 站长或被授予 article_reviewer 权限的用户可读全部稿件（审核后台要看 pending）
drop policy if exists "submissions_select_admin" on public.submissions;
create policy "submissions_select_admin"
  on public.submissions for select
  to authenticated
  using (public.has_permission('article_reviewer'));

-- 3.4 站长或被授予 article_reviewer 权限的用户可更新状态（通过 / 拒绝）
drop policy if exists "submissions_update_admin" on public.submissions;
create policy "submissions_update_admin"
  on public.submissions for update
  to authenticated
  using (public.has_permission('article_reviewer'))
  with check (public.has_permission('article_reviewer'));

-- ========== 4. 刷新缓存 ==========
notify pgrst, 'reload schema';

-- 说明：
-- - 站长邮箱在 is_site_owner() 函数中；其他审核员由 supabase-permissions.sql 授予 article_reviewer。
-- - 通过 = 把 status 改成 approved；拒绝 = 改成 rejected。改完索引页自动更新，无需重新部署。
-- - status 只能取 pending / approved / rejected 三者之一。
