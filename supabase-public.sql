-- ============================================================
-- 公开信息 / 目录 / 排行榜 / 私信 uid 搜索 更新脚本（幂等）
-- 在 Supabase → SQL Editor → New query 粘贴后点 Run
-- 依赖：profiles 已执行 supabase-profiles.sql + supabase-level.sql + supabase-uid.sql
-- ============================================================

-- 1) 升级私信搜索函数：昵称 / 邮箱 / UID 三合一，并返回 uid 供前端显示
-- 旧版返回列没有 uid，Postgres 不允许用 create or replace 改返回类型，故先 drop
drop function if exists public.search_users(text);
create or replace function public.search_users(q text)
returns table (id uuid, uid bigint, nickname text, email text, avatar_url text)
language sql
security definer
set search_path = public, auth
as $$
  select p.id, p.uid, p.nickname, u.email, p.avatar_url
  from public.profiles p
  join auth.users u on u.id = p.id
  where p.id <> auth.uid()
    and (
      q is null or q = ''
      or p.nickname ilike '%' || q || '%'
      or u.email ilike '%' || q || '%'
      or (p.uid is not null and p.uid::text like '%' || q || '%')
    )
  order by p.nickname asc nulls last, u.email asc
  limit 50;
$$;

revoke all on function public.search_users(text) from public;
grant execute on function public.search_users(text) to authenticated;

-- 2) 单个用户公开资料（给 ?uid= 页用，含加入时间，不含邮箱）
create or replace function public.public_user_info(p_uid bigint)
returns table (
  id uuid, uid bigint, nickname text, avatar_url text, bio text,
  points integer, streak integer, title text, joined_at timestamptz
)
language sql
security definer
set search_path = public, auth
as $$
  select p.id, p.uid, p.nickname, p.avatar_url, p.bio,
         p.points, p.streak, p.title, u.created_at
  from public.profiles p
  join auth.users u on u.id = p.id
  where p.uid = p_uid
  limit 1;
$$;

revoke all on function public.public_user_info(bigint) from public;
grant execute on function public.public_user_info(bigint) to anon, authenticated;

-- 3) 用户目录（访客可读：uid / 昵称 / 头像 / 积分 / 称号 / 加入时间）
create or replace function public.public_user_directory()
returns table (
  uid bigint, nickname text, avatar_url text, points integer, title text, joined_at timestamptz
)
language sql
security definer
set search_path = public, auth
as $$
  select p.uid, p.nickname, p.avatar_url, p.points, p.title, u.created_at
  from public.profiles p
  join auth.users u on u.id = p.id
  where p.uid is not null
  order by p.uid asc;
$$;

revoke all on function public.public_user_directory() from public;
grant execute on function public.public_user_directory() to anon, authenticated;

-- 4) 等级排行榜（按积分降序，积分同则按加入时间早的在前）
create or replace function public.public_leaderboard()
returns table (
  uid bigint, nickname text, avatar_url text, points integer, title text, joined_at timestamptz
)
language sql
security definer
set search_path = public, auth
as $$
  select p.uid, p.nickname, p.avatar_url, p.points, p.title, u.created_at
  from public.profiles p
  join auth.users u on u.id = p.id
  where p.uid is not null
  order by p.points desc nulls last, u.created_at asc
  limit 100;
$$;

revoke all on function public.public_leaderboard() from public;
grant execute on function public.public_leaderboard() to anon, authenticated;

-- 5) 刷新缓存
notify pgrst, 'reload schema';

-- 说明：
-- - 这些函数用 security definer 联表 auth.users 取加入时间，但只返回非敏感字段，不暴露邮箱。
-- - 未执行本脚本时：加入时间不显示、排行榜/目录加载失败，其余功能不受影响。
