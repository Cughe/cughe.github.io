-- ============================================================
-- 全量 Supabase SQL：一次执行即可（幂等）
-- 在 Supabase → SQL Editor → New query 粘贴全部内容后点 Run
-- 已按依赖顺序合并：profiles → uid → messages → submissions → search
--   → gallery → level → public → permissions → password → v2(大改网站)
-- 重复执行不会破坏数据；每条建表/策略/函数都使用 if not exists / drop+create / create or replace。
-- ============================================================



-- ########## 1/11  supabase-profiles.sql  ##########

-- 在 Supabase 后台 → SQL Editor → New query 中粘贴执行
-- 用于存放用户头像、昵称、个性签名
-- 本脚本可重复执行（幂等），不会因“策略已存在”而报错

-- 1. 建表（id 关联 auth.users，一个用户一条资料）
create table if not exists public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  nickname text,
  avatar_url text,
  bio text,
  updated_at timestamptz default now()
);

-- 2. 开启行级安全（RLS）
alter table public.profiles enable row level security;

-- 3. 策略：先 drop 再 create，保证重复执行不报错
drop policy if exists "profiles_select_all" on public.profiles;
create policy "profiles_select_all"
  on public.profiles for select
  using (true);

drop policy if exists "profiles_insert_own" on public.profiles;
create policy "profiles_insert_own"
  on public.profiles for insert
  to authenticated
  with check (auth.uid() = id);

drop policy if exists "profiles_update_own" on public.profiles;
create policy "profiles_update_own"
  on public.profiles for update
  to authenticated
  using (auth.uid() = id)
  with check (auth.uid() = id);

-- 4. 刷新 PostgREST schema cache（表/策略变更后前端立即生效）
notify pgrst, 'reload schema';

-- 说明：
-- - 头像存图片链接（avatar_url），把图片传到图床或 Supabase Storage 后把链接填进表单即可。
-- - 若还想限制“仅本人可删除”，可再加一条 delete 策略；当前页面没有删除功能，可不加。
-- - 如果之前已经执行过旧版本，直接重新执行本脚本即可，不会有 “already exists” 报错。


-- ########## 2/11  supabase-uid.sql  ##########

-- ============================================================
-- 用户 UID 系统建表脚本（可重复执行，幂等）
-- 在 Supabase → SQL Editor → New query 粘贴后点 Run
--
-- 说明：
--   给每个账号分配一个简短数字 uid（从 10001 起），便于分享主页链接
--   访问 login.html?uid=10001 即可查看该用户公开资料（昵称/签名/等级/称号，不含邮箱）
-- ============================================================

-- 1) profiles 加 uid 字段（唯一）
alter table public.profiles add column if not exists uid bigint unique;

-- 2) uid 序列，从 10001 起
create sequence if not exists public.profile_uid_seq start with 10001 increment by 1;

-- 3) profiles 插入时自动分配 uid
create or replace function public.fill_profile_uid()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  if new.uid is null then
    new.uid := nextval('public.profile_uid_seq');
  end if;
  return new;
end;
$$;

drop trigger if exists fill_profile_uid on public.profiles;
create trigger fill_profile_uid
before insert on public.profiles
for each row execute function public.fill_profile_uid();

-- 4) 回填：给已有但缺 uid 的用户补上
update public.profiles set uid = nextval('public.profile_uid_seq') where uid is null;

-- 5) 新用户注册时自动建 profile 行（随后由上面的 trigger 分配 uid）
create or replace function public.create_profile_for_new_user()
returns trigger
language plpgsql
security definer
set search_path = public
as $$
begin
  insert into public.profiles (id) values (new.id) on conflict (id) do nothing;
  return new;
end;
$$;

drop trigger if exists on_auth_user_created on auth.users;
create trigger on_auth_user_created
after insert on auth.users
for each row execute function public.create_profile_for_new_user();

-- 6) 刷新 API 缓存
notify pgrst, 'reload schema';


-- ########## 3/11  supabase-messages.sql  ##########

-- 在 Supabase 后台 → SQL Editor → New query 中粘贴执行
-- 私信系统：messages 表 + 行级安全（RLS），可重复执行

-- ========== 1. 建表 ==========
create table if not exists public.messages (
  id uuid primary key default gen_random_uuid(),
  sender_id uuid not null references auth.users(id) on delete cascade,
  receiver_id uuid not null references auth.users(id) on delete cascade,
  content text not null,
  read boolean not null default false,
  created_at timestamptz default now()
);

-- 常用查询索引
create index if not exists messages_sender_idx on public.messages(sender_id);
create index if not exists messages_receiver_idx on public.messages(receiver_id);

-- ========== 2. 开启行级安全 ==========
alter table public.messages enable row level security;

-- ========== 3. 策略（先删后建） ==========

-- 3.1 只有收发双方能看某条消息
drop policy if exists "messages_select_participants" on public.messages;
create policy "messages_select_participants"
  on public.messages for select
  to authenticated
  using (auth.uid() = sender_id or auth.uid() = receiver_id);

-- 3.2 只能以自己身份发消息
drop policy if exists "messages_insert_own" on public.messages;
create policy "messages_insert_own"
  on public.messages for insert
  to authenticated
  with check (auth.uid() = sender_id);

-- 3.3 只有接收方能更新（标记已读）
drop policy if exists "messages_update_receiver" on public.messages;
create policy "messages_update_receiver"
  on public.messages for update
  to authenticated
  using (auth.uid() = receiver_id)
  with check (auth.uid() = receiver_id);

-- ========== 4. 开启 Realtime（实时收消息） ==========
-- 把 messages 表加入 supabase_realtime 发布（已加入则忽略报错）
do $$
begin
  if not exists (
    select 1 from pg_publication_tables
    where pubname = 'supabase_realtime' and schemaname = 'public' and tablename = 'messages'
  ) then
    alter publication supabase_realtime add table public.messages;
  end if;
end $$;

-- ========== 5. 刷新缓存 ==========
notify pgrst, 'reload schema';

-- 说明：
-- - 私信仅收发双方可见，且只能以登录自己身份发送，安全由 RLS 保证。
-- - Realtime 已开启，对方发消息时你的私信面板会实时刷新（无需手动刷新页面）。
-- - 用户列表读的是 profiles 表（昵称/头像），所以要先执行过 supabase-profiles.sql 建档。


-- ########## 4/11  supabase-submissions.sql  ##########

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
  reviewed_at timestamptz,
  points_awarded boolean not null default false
);

-- 投稿积分已发放标记（老表升级用）
alter table public.submissions add column if not exists points_awarded boolean not null default false;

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

-- ========== 4. 投稿通过奖励积分（只奖励一次） ==========
create or replace function public.award_submission_points()
returns trigger
language plpgsql
security definer
set search_path = public, auth
as $$
begin
  if new.status = 'approved'
     and old.status is distinct from 'approved'
     and coalesce(old.points_awarded, false) = false
     and new.user_id is not null then
    update public.profiles
       set points = greatest(100, coalesce(points, 100) + 50)
     where id = new.user_id;
    new.points_awarded := true;
  end if;
  return new;
end;
$$;

drop trigger if exists submissions_award_points on public.submissions;
create trigger submissions_award_points
before update of status on public.submissions
for each row execute function public.award_submission_points();

-- ========== 5. 刷新缓存 ==========
notify pgrst, 'reload schema';

-- 说明：
-- - 站长邮箱在 is_site_owner() 函数中；其他审核员由 supabase-permissions.sql 授予 article_reviewer。
-- - 通过 = 把 status 改成 approved；拒绝 = 改成 rejected。改完索引页自动更新，无需重新部署。
-- - 投稿从非 approved 变为 approved 时，自动给投稿用户加 50 积分，且只奖励一次。
-- - status 只能取 pending / approved / rejected 三者之一。


-- ########## 5/11  supabase-search.sql  ##########

-- 私信用户搜索：按昵称 / 邮箱 / UID 查找用户（在 Supabase → SQL Editor → New query 执行）
-- profiles 表没有 email，邮箱存在 auth.users，故用 security definer 函数联表查询。
-- 本文件已升级为返回 uid 的版本（与 supabase-public.sql 一致），可重复执行。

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

-- 只授权登录用户调用
revoke all on function public.search_users(text) from public;
grant execute on function public.search_users(text) to authenticated;

-- 刷新 PostgREST schema cache
notify pgrst, 'reload schema';

-- 说明：
-- - 不填搜索词（或留空）时返回全部其他用户；填了则匹配昵称、邮箱或 UID（不区分大小写、模糊匹配）。
-- - 函数排除了当前用户自己，且只返回 id/uid/昵称/邮箱/头像，不涉及密码等敏感信息。
-- - 前端若调用失败会回退到只查 profiles 的昵称/UID 搜索，不执行本脚本也能按昵称找人，但搜不了邮箱。


-- ########## 6/11  supabase-gallery.sql  ##########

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


-- ########## 7/11  supabase-level.sql  ##########

-- ============================================================
-- 等级 / 积分 / 称号 系统建表脚本（可重复执行，幂等）
-- 在 Supabase → SQL Editor → New query 粘贴后点 Run
--
-- 参数约定：
--   初始积分 100 = 1 级；等级 = floor(log2(points/100)) + 1，每翻倍升一级
--   签到等差积分：连续第 n 天领 20n 分（20,40,60,80,...），断签重新从 20 开始
--   升级不扣积分，积分只增不减
--   称号：用户申请 → 管理员审核，每人每 3 天只能申请 / 修改一次
--   管理员邮箱：cyq142857@outlook.com（与 review.html 保持一致）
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

-- 1) profiles 扩展字段
alter table public.profiles add column if not exists points integer not null default 100;
alter table public.profiles add column if not exists streak integer not null default 0;
alter table public.profiles add column if not exists last_checkin date;
alter table public.profiles add column if not exists title text;
alter table public.profiles add column if not exists title_updated_at timestamptz;

-- 2) 称号申请记录表
create table if not exists public.title_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  title text not null,
  status text not null default 'pending',
  created_at timestamptz not null default now(),
  reviewed_at timestamptz
);

create index if not exists title_requests_user_idx on public.title_requests (user_id, created_at desc);

-- 3) RLS
alter table public.title_requests enable row level security;

drop policy if exists title_requests_select on public.title_requests;
create policy title_requests_select on public.title_requests
  for select to authenticated using (
    auth.uid() = user_id
    or public.has_permission('title_reviewer')
  );

-- insert 统一走 RPC（security definer），不需要单独策略

-- 4) 签到 RPC：连续第 n 天领 20n 分
create or replace function public.check_in()
returns table (gained integer, total_points integer, streak_days integer, checked_today boolean)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_today date := (now() at time zone 'Asia/Shanghai')::date;
  v_last date;
  v_streak integer;
  v_gain integer;
  v_points integer;
begin
  if v_uid is null then raise exception '请先登录'; end if;

  -- 保证 profile 行存在（用户可能从未填过资料）
  insert into public.profiles (id) values (v_uid) on conflict (id) do nothing;

  select last_checkin, coalesce(streak, 0), coalesce(points, 100)
    into v_last, v_streak, v_points
    from public.profiles where id = v_uid;

  if v_last = v_today then
    return query select 0, v_points, v_streak, true;
    return;
  end if;

  if v_last = v_today - 1 then
    v_streak := v_streak + 1;
  else
    v_streak := 1;
  end if;

  v_gain := 20 * v_streak;          -- 等差：第 n 天 = 20n
  v_points := v_points + v_gain;

  update public.profiles
    set points = v_points, streak = v_streak, last_checkin = v_today
    where id = v_uid;

  return query select v_gain, v_points, v_streak, false;
end;
$$;

-- 5) 申请 / 修改称号 RPC：每人每 3 天一次
create or replace function public.request_title(p_title text)
returns table (ok boolean, message text, next_at timestamptz)
language plpgsql
security definer
set search_path = public
as $$
declare
  v_uid uuid := auth.uid();
  v_last timestamptz;
  v_title text := btrim(p_title);
begin
  if v_uid is null then raise exception '请先登录'; end if;
  if v_title is null or length(v_title) < 1 or length(v_title) > 16 then
    return query select false, '称号需 1-16 个字符', null::timestamptz;
    return;
  end if;

  insert into public.profiles (id) values (v_uid) on conflict (id) do nothing;

  select created_at into v_last
    from public.title_requests where user_id = v_uid
    order by created_at desc limit 1;

  if v_last is not null and now() - v_last < interval '3 days' then
    return query select false, '每 3 天只能申请或修改一次称号', v_last + interval '3 days';
    return;
  end if;

  insert into public.title_requests (user_id, title) values (v_uid, v_title);
  return query select true, '申请已提交，等待管理员审核', null::timestamptz;
end;
$$;

-- 6) 站长或被授予 title_reviewer 权限的审核 RPC：通过则写入 profiles.title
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
  if not public.has_permission('title_reviewer') then
    raise exception '无审核权限';
  end if;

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

-- 7) 授权
grant execute on function public.check_in() to authenticated;
grant execute on function public.request_title(text) to authenticated;
grant execute on function public.approve_title(uuid, boolean) to authenticated;

-- 8) 刷新 API 缓存
notify pgrst, 'reload schema';


-- ########## 8/11  supabase-public.sql  ##########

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


-- ########## 9/11  supabase-permissions.sql  ##########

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


-- ########## 10/11  supabase-password.sql  ##########

-- ============================================================
-- 修改密码：后台重置申请（可重复执行，幂等）
-- 在 Supabase → SQL Editor → New query 粘贴后点 Run
--
-- 方式一：用户自己输入原密码 + 新密码，前端直接调用 Supabase Auth 修改。
-- 方式二：用户提交申请，站长在 Supabase Auth 后台重置后，在 admin.html 标记完成。
-- 本文件只负责方式二所需的申请记录表与站长 RPC。
-- ============================================================

create or replace function public.is_site_owner()
returns boolean language plpgsql stable security definer set search_path = public, auth
as $$ begin
  return exists (
    select 1 from auth.users
    where id = auth.uid() and lower(coalesce(email, '')) = 'cyq142857@outlook.com'
  );
end; $$;

grant execute on function public.is_site_owner() to anon, authenticated;

-- 1) 申请表
create table if not exists public.password_requests (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  reason text,
  status text not null default 'pending' check (status in ('pending', 'done', 'rejected')),
  created_at timestamptz not null default now(),
  reviewed_at timestamptz
);

create index if not exists password_requests_status_idx on public.password_requests (status, created_at desc);
create index if not exists password_requests_user_idx on public.password_requests (user_id, created_at desc);

alter table public.password_requests enable row level security;

drop policy if exists password_requests_insert_own on public.password_requests;
create policy password_requests_insert_own on public.password_requests
  for insert to authenticated with check (auth.uid() = user_id);

drop policy if exists password_requests_select_own on public.password_requests;
create policy password_requests_select_own on public.password_requests
  for select to authenticated using (auth.uid() = user_id);

-- 2) 用户提交申请：每人同时只允许一条待处理申请
create or replace function public.request_password_change(p_reason text)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
begin
  if auth.uid() is null then raise exception '请先登录'; end if;
  if exists (
    select 1 from public.password_requests
    where user_id = auth.uid() and status = 'pending'
  ) then
    raise exception '已有待处理申请，请等待站长处理';
  end if;

  insert into public.password_requests (user_id, reason)
  values (auth.uid(), left(coalesce(p_reason, ''), 500));
end;
$$;

grant execute on function public.request_password_change(text) to authenticated;

-- 3) 站长读取申请列表
create or replace function public.admin_list_password_requests()
returns table (
  id uuid, user_id uuid, uid bigint, nickname text, email text,
  reason text, status text, created_at timestamptz
)
language plpgsql
security definer
set search_path = public, auth
as $$
begin
  if not public.is_site_owner() then raise exception '无权限'; end if;
  return query
    select r.id::uuid,
           r.user_id::uuid,
           p.uid::bigint,
           p.nickname::text,
           u.email::text,
           r.reason::text,
           r.status::text,
           r.created_at::timestamptz
    from public.password_requests r
    left join public.profiles p on p.id = r.user_id
    left join auth.users u on u.id = r.user_id
    order by case when r.status = 'pending' then 0 else 1 end, r.created_at desc;
end;
$$;

grant execute on function public.admin_list_password_requests() to authenticated;

-- 4) 站长标记处理结果（真正的密码重置在 Supabase Auth 后台完成）
create or replace function public.admin_update_password_request(p_id uuid, p_status text)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
begin
  if not public.is_site_owner() then raise exception '无权限'; end if;
  if p_status not in ('done', 'rejected') then raise exception '状态无效'; end if;

  update public.password_requests
     set status = p_status, reviewed_at = now()
   where id = p_id and status = 'pending';
end;
$$;

grant execute on function public.admin_update_password_request(uuid, text) to authenticated;

notify pgrst, 'reload schema';


-- ########## 11/11  supabase-v2.sql  ##########

-- ============================================================
-- 大改网站 · 扩展脚本（可重复执行，幂等）
-- 覆盖：公告时间戳 / 页面 Markdown / 全服聊天 / @ 提及 /
--       举报与惩罚 / 作品点赞收藏 / 文章作者编辑删除 / 最后登录时间
-- 依赖：先执行 supabase-all.sql（含 profiles / permissions / submissions 等）
-- 站长邮箱 cyq142857@outlook.com 自动拥有全部管理权限。
-- ============================================================

-- 权限判断函数（重复声明，便于单独执行本脚本）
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

-- ========== 1. profiles 增加最后登录时间 ==========
alter table public.profiles add column if not exists last_login_at timestamptz;

create or replace function public.touch_last_login()
returns void language plpgsql security definer set search_path = public, auth
as $$ begin
  if auth.uid() is not null then
    update public.profiles set last_login_at = now() where id = auth.uid();
  end if;
end; $$;
grant execute on function public.touch_last_login() to authenticated;

-- ========== 2. 公告（带开始/结束日期） ==========
create table if not exists public.announcements (
  id uuid primary key default gen_random_uuid(),
  content text not null,
  starts_at timestamptz not null default now(),
  ends_at timestamptz,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
alter table public.announcements enable row level security;

drop policy if exists announcements_read on public.announcements;
create policy announcements_read on public.announcements
  for select to anon, authenticated using (
    (starts_at is null or starts_at <= now())
    and (ends_at is null or ends_at >= now())
  );

drop policy if exists announcements_admin on public.announcements;
create policy announcements_admin on public.announcements
  for all to authenticated using (public.has_permission('home_editor'))
  with check (public.has_permission('home_editor'));

-- 站长/首页编辑：列出全部（含未生效）
create or replace function public.admin_list_announcements()
returns table (id uuid, content text, starts_at timestamptz, ends_at timestamptz, created_at timestamptz)
language plpgsql security definer set search_path = public, auth
as $$ begin
  if not public.has_permission('home_editor') then raise exception '无权限'; end if;
  return query select a.id, a.content, a.starts_at, a.ends_at, a.created_at
    from public.announcements a order by a.created_at desc;
end; $$;

create or replace function public.admin_save_announcement(
  p_id uuid, p_content text, p_starts_at timestamptz, p_ends_at timestamptz
)
returns void language plpgsql security definer set search_path = public, auth
as $$ begin
  if not public.has_permission('home_editor') then raise exception '无权限'; end if;
  if p_id is null then
    insert into public.announcements (content, starts_at, ends_at, created_by)
    values (coalesce(p_content,''), coalesce(p_starts_at, now()), p_ends_at, auth.uid());
  else
    update public.announcements
       set content = coalesce(p_content,''), starts_at = coalesce(p_starts_at, now()), ends_at = p_ends_at
     where id = p_id;
  end if;
end; $$;

create or replace function public.admin_delete_announcement(p_id uuid)
returns void language plpgsql security definer set search_path = public, auth
as $$ begin
  if not public.has_permission('home_editor') then raise exception '无权限'; end if;
  delete from public.announcements where id = p_id;
end; $$;

grant execute on function public.admin_list_announcements() to authenticated;
grant execute on function public.admin_save_announcement(uuid, text, timestamptz, timestamptz) to authenticated;
grant execute on function public.admin_delete_announcement(uuid) to authenticated;

-- ========== 3. 页面 Markdown（本站说明 / 关于我们 / 加入我们 / 如何投稿） ==========
create table if not exists public.pages (
  key text primary key,
  content text not null default '',
  updated_by uuid references auth.users(id) on delete set null,
  updated_at timestamptz not null default now()
);
insert into public.pages (key, content) values
  ('intro', ''), ('about', ''), ('join', ''), ('howto', '')
on conflict (key) do nothing;

alter table public.pages enable row level security;
drop policy if exists pages_read on public.pages;
create policy pages_read on public.pages for select to anon, authenticated using (true);
drop policy if exists pages_admin on public.pages;
create policy pages_admin on public.pages
  for all to authenticated using (public.has_permission('home_editor'))
  with check (public.has_permission('home_editor'));

create or replace function public.admin_save_page(p_key text, p_content text)
returns void language plpgsql security definer set search_path = public, auth
as $$ begin
  if not public.has_permission('home_editor') then raise exception '无权限'; end if;
  if p_key not in ('intro','about','join','howto') then raise exception '未知页面'; end if;
  insert into public.pages (key, content, updated_by, updated_at)
  values (p_key, coalesce(p_content,''), auth.uid(), now())
  on conflict (key) do update set content = excluded.content, updated_by = excluded.updated_by, updated_at = now();
end; $$;

-- 返回页面内容与最后编辑者 UID（公开）
create or replace function public.get_page(p_key text)
returns table (content text, editor_uid bigint, updated_at timestamptz)
language plpgsql security definer set search_path = public, auth
as $$ begin
  return query
    select pg.content::text, p.uid::bigint, pg.updated_at::timestamptz
    from public.pages pg
    left join public.profiles p on p.id = pg.updated_by
    where pg.key = p_key;
end; $$;

grant execute on function public.admin_save_page(text, text) to authenticated;
grant execute on function public.get_page(text) to anon, authenticated;

-- ========== 4. 全服聊天 + @ 提及 ==========
create table if not exists public.chat_messages (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  content text not null,
  created_at timestamptz not null default now()
);
create index if not exists chat_messages_created_idx on public.chat_messages (created_at desc);
alter table public.chat_messages enable row level security;

drop policy if exists chat_read on public.chat_messages;
create policy chat_read on public.chat_messages for select to anon, authenticated using (true);
drop policy if exists chat_insert on public.chat_messages;
create policy chat_insert on public.chat_messages
  for insert to authenticated with check (auth.uid() = user_id);
drop policy if exists chat_delete_own on public.chat_messages;
create policy chat_delete_own on public.chat_messages
  for delete to authenticated using (auth.uid() = user_id or public.is_site_owner());

-- 封号用户不能发言（通过 RPC 校验）
create or replace function public.chat_send(p_content text)
returns void language plpgsql security definer set search_path = public, auth
as $$ begin
  if auth.uid() is null then raise exception '请先登录'; end if;
  if exists (select 1 from public.punishments
             where user_id = auth.uid() and active = true
               and kind = 'ban_login' and (until_at is null or until_at > now())) then
    raise exception '账号处于封禁期';
  end if;
  insert into public.chat_messages (user_id, content) values (auth.uid(), coalesce(p_content,''));
end; $$;
grant execute on function public.chat_send(text) to authenticated;

-- ========== 5. 举报与惩罚 ==========
create table if not exists public.reports (
  id uuid primary key default gen_random_uuid(),
  reporter_id uuid not null references auth.users(id) on delete cascade,
  target_uid bigint not null,
  reason text not null,
  status text not null default 'pending' check (status in ('pending','handled','rejected')),
  created_at timestamptz not null default now()
);
alter table public.reports enable row level security;

drop policy if exists reports_insert on public.reports;
create policy reports_insert on public.reports
  for insert to authenticated with check (auth.uid() = reporter_id);
drop policy if exists reports_select on public.reports;
create policy reports_select on public.reports
  for select to authenticated using (
    auth.uid() = reporter_id or public.has_permission('article_reviewer') or public.is_site_owner()
  );

-- 被判乱举报者不能举报
create or replace function public.submit_report(p_uid bigint, p_reason text)
returns void language plpgsql security definer set search_path = public, auth
as $$ begin
  if auth.uid() is null then raise exception '请先登录'; end if;
  if exists (select 1 from public.punishments
             where user_id = auth.uid() and active = true and kind = 'revoke_report') then
    raise exception '举报功能已被限制';
  end if;
  insert into public.reports (reporter_id, target_uid, reason)
  values (auth.uid(), p_uid, coalesce(p_reason,''));
end; $$;
grant execute on function public.submit_report(bigint, text) to authenticated;

create table if not exists public.punishments (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  kind text not null check (kind in ('ban_login','revoke_report','remove_content')),
  note text,
  until_at timestamptz,
  active boolean not null default true,
  created_by uuid references auth.users(id) on delete set null,
  created_at timestamptz not null default now()
);
alter table public.punishments enable row level security;
drop policy if exists punishments_read on public.punishments;
create policy punishments_read on public.punishments
  for select to authenticated using (auth.uid() = user_id or public.is_site_owner());

-- 封禁状态供登录前查询（uid -> 是否封禁、原因、截止）
create or replace function public.check_ban(p_uid bigint)
returns table (banned boolean, kind text, note text, until_at timestamptz)
language plpgsql security definer set search_path = public, auth
as $$ begin
  return query
    select true as banned, pu.kind::text, pu.note::text, pu.until_at::timestamptz
    from public.punishments pu
    join public.profiles pr on pr.id = pu.user_id
    where pr.uid = p_uid and pu.active = true
      and pu.kind = 'ban_login'
      and (pu.until_at is null or pu.until_at > now())
    limit 1;
  if not found then
    return query select false, null::text, null::text, null::timestamptz;
  end if;
end; $$;
grant execute on function public.check_ban(bigint) to anon, authenticated;

-- 管理员处理举报：status + 可选惩罚
create or replace function public.admin_handle_report(
  p_report_id uuid, p_status text,
  p_punish_kind text default null, p_until_at timestamptz default null, p_note text default null
)
returns void language plpgsql security definer set search_path = public, auth
as $$
declare v_uid uuid;
begin
  if not public.has_permission('article_reviewer') and not public.is_site_owner() then
    raise exception '无权限'; end if;
  if p_status not in ('handled','rejected') then raise exception '状态错误'; end if;

  update public.reports set status = p_status where id = p_report_id;
  select pr.id into v_uid
    from public.reports r join public.profiles pr on pr.uid = r.target_uid
   where r.id = p_report_id;

  if p_punish_kind is not null and v_uid is not null then
    if p_punish_kind not in ('ban_login','revoke_report','remove_content') then
      raise exception '惩罚类型错误'; end if;
    insert into public.punishments (user_id, kind, note, until_at, created_by)
    values (v_uid, p_punish_kind, p_note, p_until_at, auth.uid());
  end if;
end; $$;
grant execute on function public.admin_handle_report(uuid, text, text, timestamptz, text) to authenticated;

-- 举报列表（含举报人 uid、是否已惩罚）
create or replace function public.admin_list_reports()
returns table (id uuid, reporter_uid bigint, target_uid bigint, reason text, status text,
               created_at timestamptz, punish_kind text, punish_until timestamptz)
language plpgsql security definer set search_path = public, auth
as $$
begin
  if not public.has_permission('article_reviewer') and not public.is_site_owner() then
    raise exception '无权限'; end if;
  return query
    select r.id,
           pr1.uid as reporter_uid,
           r.target_uid,
           r.reason,
           r.status,
           r.created_at,
           (select pu.kind from public.punishments pu
             where pu.user_id = (select p2.id from public.profiles p2 where p2.uid = r.target_uid)
               and pu.active = true order by pu.created_at desc limit 1) as punish_kind,
           (select pu.until_at from public.punishments pu
             where pu.user_id = (select p2.id from public.profiles p2 where p2.uid = r.target_uid)
               and pu.active = true order by pu.created_at desc limit 1) as punish_until
    from public.reports r
    left join public.profiles pr1 on pr1.id = r.reporter_id
    order by r.created_at desc;
end; $$;
grant execute on function public.admin_list_reports() to authenticated;

-- 解除惩罚
create or replace function public.admin_revoke_punishment(p_id uuid)
returns void language plpgsql security definer set search_path = public, auth
as $$ begin
  if not public.is_site_owner() then raise exception '无权限'; end if;
  update public.punishments set active = false where id = p_id;
end; $$;
grant execute on function public.admin_revoke_punishment(uuid) to authenticated;

-- ========== 6. 作品点赞 / 收藏（仅登录） ==========
create table if not exists public.post_reactions (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null references auth.users(id) on delete cascade,
  post_id text not null,
  kind text not null check (kind in ('like','favorite')),
  created_at timestamptz not null default now(),
  unique (user_id, post_id, kind)
);
create index if not exists post_reactions_post_idx on public.post_reactions (post_id, kind);
alter table public.post_reactions enable row level security;
drop policy if exists reactions_read on public.post_reactions;
create policy reactions_read on public.post_reactions for select to anon, authenticated using (true);
drop policy if exists reactions_write on public.post_reactions;
create policy reactions_write on public.post_reactions
  for all to authenticated using (auth.uid() = user_id) with check (auth.uid() = user_id);

create or replace function public.toggle_reaction(p_post_id text, p_kind text)
returns boolean language plpgsql security definer set search_path = public, auth
as $$
declare v_exists boolean;
begin
  if auth.uid() is null then raise exception '请先登录'; end if;
  if p_kind not in ('like','favorite') then raise exception '类型错误'; end if;
  select exists(select 1 from public.post_reactions
                where user_id = auth.uid() and post_id = p_post_id and kind = p_kind) into v_exists;
  if v_exists then
    delete from public.post_reactions where user_id = auth.uid() and post_id = p_post_id and kind = p_kind;
    return false;
  else
    insert into public.post_reactions (user_id, post_id, kind) values (auth.uid(), p_post_id, p_kind);
    return true;
  end if;
end; $$;
grant execute on function public.toggle_reaction(text, text) to authenticated;

create or replace function public.post_stats(p_post_id text)
returns table (likes bigint, favorites bigint, my_like boolean, my_favorite boolean)
language plpgsql security definer set search_path = public, auth
as $$ begin
  return query
    select
      (select count(*) from public.post_reactions where post_id = p_post_id and kind = 'like')::bigint,
      (select count(*) from public.post_reactions where post_id = p_post_id and kind = 'favorite')::bigint,
      exists(select 1 from public.post_reactions where post_id = p_post_id and kind = 'like' and user_id = auth.uid()),
      exists(select 1 from public.post_reactions where post_id = p_post_id and kind = 'favorite' and user_id = auth.uid());
end; $$;
grant execute on function public.post_stats(text) to anon, authenticated;

-- ========== 7. 文章作者可编辑 / 删除自己的投稿 ==========
drop policy if exists "submissions_update_own" on public.submissions;
create policy "submissions_update_own" on public.submissions
  for update to authenticated
  using (auth.uid() = user_id and status = 'pending')
  with check (auth.uid() = user_id);
drop policy if exists "submissions_delete_own" on public.submissions;
create policy "submissions_delete_own" on public.submissions
  for delete to authenticated using (auth.uid() = user_id);

-- ========== 8. 刷新缓存 ==========
notify pgrst, 'reload schema';

-- 说明：
-- - 所有管理 RPC 均以 has_permission / is_site_owner 校验，前端仅做展示。
-- - 数据库/接口错误时前端统一显示「未连接到服务器，请检查网络」。

-- ########## supabase-qm.sql  ##########
-- 皮蛋大集目录（社区）：qm_entries 表 + RLS + 初始数据（可重复执行，幂等）
-- 公开可浏览、可下载 qmdata.txt；只有 qm_editor 权限可增改删。
-- 依赖：Supabase 权限系统 / is_site_owner() / has_permission()

-- ========== 1. 权限项加入 qm_editor ==========
alter table public.user_permissions drop constraint if exists user_permissions_permission_check;
alter table public.user_permissions add constraint user_permissions_permission_check
  check (permission in ('home_editor', 'article_reviewer', 'title_reviewer', 'gallery_manager', 'qm_editor'));

-- ========== 2. 目录表 ==========
create table if not exists public.qm_entries (
  qmid bigint primary key,
  title text not null,
  authors text[] not null default '{}',
  remark text not null default '',
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id) on delete set null
);

alter table public.qm_entries enable row level security;

drop policy if exists qm_entries_select_public on public.qm_entries;
create policy qm_entries_select_public on public.qm_entries
  for select using (true);

drop policy if exists qm_entries_insert_editor on public.qm_entries;
create policy qm_entries_insert_editor on public.qm_entries
  for insert to authenticated
  with check (public.has_permission('qm_editor'));

drop policy if exists qm_entries_update_editor on public.qm_entries;
create policy qm_entries_update_editor on public.qm_entries
  for update to authenticated
  using (public.has_permission('qm_editor'))
  with check (public.has_permission('qm_editor'));

drop policy if exists qm_entries_delete_editor on public.qm_entries;
create policy qm_entries_delete_editor on public.qm_entries
  for delete to authenticated
  using (public.has_permission('qm_editor'));

grant select on public.qm_entries to anon, authenticated;
grant insert, update, delete on public.qm_entries to authenticated;

-- ========== 3. 初始数据 ==========
-- 已存在 QMID 不覆盖，避免执行本脚本时冲掉网站上的编辑。
insert into public.qm_entries (qmid, title, authors, remark) values
(1,'双向字记载',ARRAY['嘎'],''),
(2,'地球稗书·与三体',ARRAY['TV'],''),
(3,'炼金',ARRAY['嘎'],''),
(4,'炼金II',ARRAY['嘎'],''),
(5,'秦始皇记',ARRAY['舍'],''),
(6,'秦始皇记next',ARRAY['舍'],''),
(7,'炼金IV',ARRAY['嘎'],''),
(8,'炼金V',ARRAY['嘎'],''),
(9,'试说星欲',ARRAY['嘎'],''),
(10,'炼金VI',ARRAY['嘎'],''),
(11,'炼金C',ARRAY['嘎'],''),
(12,'唐人正传',ARRAY['嘎'],''),
(13,'与否共射',ARRAY['王mc'],''),
(14,'十二月二十六日新年题诗',ARRAY['嘎'],''),
(15,'AQZZ',ARRAY['大'],''),
(16,'英语作文',ARRAY['大'],''),
(17,'小论·可人呢',ARRAY['嘎'],''),
(18,'金钱的味道',ARRAY['QT'],''),
(19,'奇异传1',ARRAY['QT'],''),
(20,'奇异传2',ARRAY['QT'],''),
(21,'奇异传3',ARRAY['QT'],''),
(22,'奇异传4',ARRAY['QT'],''),
(23,'奇异传5',ARRAY['QT'],''),
(24,'奇异传6',ARRAY['QT'],''),
(25,'奇异传7',ARRAY['QT'],''),
(26,'奇异传8',ARRAY['QT'],''),
(27,'奇异传9',ARRAY['QT'],''),
(28,'奇异传10',ARRAY['嘎'],''),
(29,'奇异传11',ARRAY['QT'],''),
(30,'奇异传12',ARRAY['嘎'],''),
(31,'奇异传13',ARRAY['QT'],''),
(32,'奇异传14',ARRAY['QT'],''),
(33,'奇异传15',ARRAY['QT'],''),
(34,'奇异传16',ARRAY['QT'],''),
(35,'为何“杀鸡儆猴”？',ARRAY['嘎'],''),
(36,'作业阴谋论',ARRAY['嘎'],''),
(37,'社会的悲哀',ARRAY['嘎'],''),
(38,'欲',ARRAY['嘎'],''),
(39,'Tq的压力（N）',ARRAY['嘎'],''),
(40,'关于Tq在2026年9月11日9点整前后所讲之话',ARRAY['嘎'],''),
(41,'小论·序',ARRAY['嘎'],''),
(42,'小论·序三',ARRAY['嘎'],''),
(43,'论·《论<“小论”·序·三>》',ARRAY['大'],''),
(44,'书生诗',ARRAY['嘎'],''),
(45,'小论·本心',ARRAY['嘎'],''),
(46,'小论·序二',ARRAY['嘎'],''),
(47,'小论·生&死',ARRAY['嘎'],''),
(48,'我该向着哪里',ARRAY['嘎'],''),
(49,'小论·表面',ARRAY['嘎'],''),
(50,'小论·本心II',ARRAY['嘎'],''),
(51,'秋天',ARRAY['嘎'],''),
(52,'小论·学过与否',ARRAY['嘎'],''),
(53,'阳光的背面一、利鹰帝国',ARRAY['嘎'],''),
(54,'阳光的背面二、生活',ARRAY['嘎'],''),
(55,'阳光的背面三、命案',ARRAY['嘎'],''),
(56,'阳光的背面四、露面',ARRAY['嘎'],''),
(57,'阳光的背面五、腐败',ARRAY['嘎'],''),
(58,'阳光的背面六、声音',ARRAY['嘎'],''),
(59,'信竞',ARRAY['嘎'],''),
(60,'房',ARRAY['嘎'],''),
(61,'山头骑马',ARRAY['嘎'],''),
(62,'谈古代钱币',ARRAY['嘎'],''),
(63,'谓量之惑',ARRAY['嘎'],''),
(64,'小论·反对',ARRAY['嘎'],''),
(65,'小论·意义（重写）',ARRAY['嘎'],''),
(66,'一·抄&批·培根随笔·蒲隆译',ARRAY['嘎'],''),
(67,'小论·真理',ARRAY['嘎'],''),
(68,'言逸·昨夜作业',ARRAY['嘎'],''),
(69,'言逸·渡山',ARRAY['嘎'],''),
(70,'言逸杂序',ARRAY['嘎'],''),
(71,'阳光的背面七、美梦',ARRAY['嘎'],''),
(72,'表面人生的几大悲哀',ARRAY['嘎'],''),
(73,'无题（又名“面子”）',ARRAY['嘎'],''),
(74,'小论·Cuhge国从麦块分离',ARRAY['嘎'],''),
(75,'公信力何在',ARRAY['嘎'],''),
(76,'小论·规则',ARRAY['嘎'],''),
(77,'赞elder-guardion于09202之文章',ARRAY['嘎'],''),
(78,'阳光的背面八、麻烦',ARRAY['嘎'],''),
(79,'阳光的背面九、信',ARRAY['嘎'],''),
(80,'Compare',ARRAY['嘎'],''),
(81,'朽木不可雕',ARRAY['大'],''),
(82,'续《囫囵吞枣》',ARRAY['大'],''),
(83,'吃tur',ARRAY['大'],''),
(84,'A FUN&USEFUL LANGUAGE',ARRAY['大'],''),
(85,'套娃字说明',ARRAY['大'],''),
(86,'yep代yes条约',ARRAY['大'],''),
(87,'明日の凶杀',ARRAY['大'],''),
(88,'诗合',ARRAY['大'],''),
(89,'D的故事',ARRAY['大'],''),
(90,'路遥随谈录·朕说上联你对下联',ARRAY['大','大''s dad'],''),
(91,'暗号',ARRAY['大'],''),
(92,'证：不思不学风险高',ARRAY['大'],''),
(93,'问长者（一）',ARRAY['大'],''),
(94,'藏经石',ARRAY['大'],''),
(95,'圖畫大（の）集',ARRAY['大'],''),
(96,'Q的世界观',ARRAY['大'],''),
(97,'Cughe语法（DD版）',ARRAY['大'],''),
(98,'舌音',ARRAY['大'],''),
(99,'TAの故事（一）',ARRAY['大'],''),
(100,'TAの故事（一）easy版',ARRAY['大'],''),
(101,'修正带四言',ARRAY['嘎'],''),
(102,'《论》·大标题',ARRAY['大'],''),
(103,'《论》·好',ARRAY['大'],''),
(104,'《论·序》',ARRAY['大'],''),
(105,'虾说·序',ARRAY['大'],''),
(106,'本·序',ARRAY['大'],''),
(107,'新辞·上学',ARRAY['大'],''),
(108,'MEN&BEES',ARRAY['大'],''),
(109,'凡间所见·引子',ARRAY['大'],''),
(110,'凡间所见·（1）',ARRAY['大'],''),
(111,'凡间所见·（2）',ARRAY['大'],''),
(112,'凡间所见·（3）',ARRAY['大'],''),
(113,'凡间所见·（4）',ARRAY['大'],'残'),
(114,'纽斯',ARRAY['大'],''),
(115,'哈！哈，哈？',ARRAY['大'],''),
(116,'蓝莓巧克力苏打饼干一、东行漫记',ARRAY['舍','熊'],''),
(117,'蓝莓巧克力苏打饼干二、比特萝卜和鸸鹋汉堡',ARRAY['舍','熊'],''),
(118,'蓝莓巧克力苏打饼干三、西班牙人的金币',ARRAY['舍','熊'],''),
(119,'蓝莓巧克力苏打饼干四、游荡',ARRAY['舍','熊'],''),
(120,'蓝莓巧克力苏打饼干五、大宇宙百科知识',ARRAY['舍','熊'],''),
(121,'蓝莓巧克力苏打饼干六、东骡马帝国',ARRAY['舍','熊'],''),
(122,'理性与非理性一、关于上帝',ARRAY['E4'],''),
(123,'理性与非理性二、关于理性与非理性',ARRAY['E4'],''),
(124,'理性与非理性三、宇宙之根源，世界之起始',ARRAY['E4'],''),
(125,'理性与非理性四、神话所蕴藏之物',ARRAY['E4'],''),
(126,'理性与非理性五、人类之起源',ARRAY['E4'],''),
(127,'理性与非理性六、灵魂、精神与思考',ARRAY['E4'],''),
(128,'理性与非理性七、轮回',ARRAY['E4'],''),
(129,'理性与非理性八、伟大的科学',ARRAY['E4'],''),
(130,'理性与非理性九、神学与哲学',ARRAY['E4'],''),
(131,'理性与非理性十、万物之本质',ARRAY['E4'],''),
(132,'共有知识与公共知识',ARRAY['嘎'],''),
(133,'客观还是主观',ARRAY['嘎'],''),
(134,'怪梦诗集',ARRAY['嘎'],''),
(135,'好诗·其二',ARRAY['舍'],''),
(136,'泊北极·好诗·其五',ARRAY['舍'],''),
(137,'桀人（又名《哈（hǎ）人》）',ARRAY['嘎'],''),
(138,'锑寇',ARRAY['嘎'],''),
(139,'Q''s 分类',ARRAY['嘎'],''),
(140,'好诗·赠熊·其六',ARRAY['舍'],''),
(141,'隔离',ARRAY['嘎'],''),
(142,'科幻文言文（一）',ARRAY['舍'],''),
(143,'杂志笔记',ARRAY['大'],''),
(144,'他人',ARRAY['嘎'],''),
(145,'关于英格兰队与凯恩的前景',ARRAY['QT'],''),
(146,'七村记',ARRAY['大','嘎'],''),
(147,'antijodi',ARRAY['嘎'],''),
(148,'ANTI-作业',ARRAY['嘎'],''),
(149,'言逸·诗言十三·其一',ARRAY['嘎'],''),
(150,'为何要学英语',ARRAY['QT'],''),
(151,'好诗·其一',ARRAY['舍'],''),
(152,'好诗·其三·咏熊',ARRAY['舍'],''),
(153,'好事·好诗·其四',ARRAY['舍'],''),
(154,'炼金VII',ARRAY['嘎'],''),
(155,'作文投稿',ARRAY['大'],''),
(156,'方言&婴语',ARRAY['大'],''),
(157,'赤兔重生',ARRAY['大'],''),
(158,'朱氏风云',ARRAY['大'],''),
(159,'清醒梦·引序',ARRAY['嘎'],''),
(160,'圆1',ARRAY['xp'],''),
(161,'圆',ARRAY['大'],''),
(162,'水',ARRAY['大'],''),
(163,'雨与泪',ARRAY['大'],''),
(164,'窗外',ARRAY['大'],''),
(165,'声母转化表',ARRAY['大','嘎'],''),
(166,'M——C语言',ARRAY['大'],''),
(167,'winter对话录',ARRAY['嘎'],''),
(168,'兵法笔记',ARRAY['大'],''),
(169,'先人谈·引子',ARRAY['大'],''),
(170,'神奇！',ARRAY['大'],''),
(171,'圆圈',ARRAY['嘎'],''),
(172,'哦',ARRAY['嘎'],''),
(173,'检讨书',ARRAY['QT'],''),
(174,'造船记',ARRAY['嘎'],''),
(175,'闲雅·（一）',ARRAY['大'],''),
(176,'模拟考前·妄想曲',ARRAY['嘎'],''),
(177,'模拟考中·吃',ARRAY['嘎'],''),
(178,'期末考后·圈',ARRAY['嘎'],''),
(179,'开学前·困',ARRAY['嘎'],''),
(180,'英才艸木大典·序言',ARRAY['大'],''),
(181,'英才艸木大典·帝序',ARRAY['大'],''),
(182,'英才艸木大典·正文',ARRAY['大'],''),
(183,'因下雨无法进行课外活动',ARRAY['嘎'],''),
(184,'“饮料时代”再度掘起？',ARRAY['嘎'],''),
(185,'地下室密码泄露？',ARRAY['嘎'],''),
(186,'土豆主义万岁！',ARRAY['嘎'],''),
(187,'运动会！',ARRAY['嘎'],''),
(188,'杨迪元：李沛宸暗杀未遂，反被老师惩治',ARRAY['小π'],''),
(189,'蒋昱航捡到十元钱买水',ARRAY['嘎'],''),
(190,'学校杂诗（其一）',ARRAY['QT'],''),
(191,'秋天',ARRAY['熊'],'残'),
(192,'因流感而隔离',ARRAY['嘎'],''),
(193,'表演风采',ARRAY['嘎'],''),
(194,'秋假！秋假！',ARRAY['嘎'],''),
(195,'苦力怕（其一）',ARRAY['舍'],''),
(196,'村民（其一）',ARRAY['舍'],''),
(197,'Sixteenのtaste',ARRAY['嘎'],''),
(198,'食堂&教室',ARRAY['嘎'],''),
(200,'如果让我写家乡',ARRAY['嘎'],''),
(201,'皮球之义与嘎枝',ARRAY['嘎'],''),
(202,'第十三个纪元',ARRAY['嘎'],''),
(203,'一月十五日下午第一节课下课录',ARRAY['嘎'],''),
(204,'又被占了',ARRAY['嘎'],''),
(205,'单线同路反行',ARRAY['嘎'],''),
(206,'月罚十掌',ARRAY['嘎'],''),
(207,'混乱的麦块生物',ARRAY['嘎'],''),
(208,'Ta的情趣',ARRAY['QT'],''),
(209,'人生所需',ARRAY['嘎'],''),
(210,'有的时候吧感觉',ARRAY['嘎'],''),
(211,'Mab（N）',ARRAY['嘎'],''),
(212,'此文致某位自大的揣测者',ARRAY['嘎'],''),
(213,'狂艹集·为什么要学政治？',ARRAY['大'],''),
(214,'狂艹集·论六字箴言',ARRAY['大'],''),
(215,'乡思',ARRAY['熊'],''),
(216,'写作练习（一）',ARRAY['熊'],''),
(218,'麦块新语',ARRAY['E4'],''),
(219,'麦块生物百科全书',ARRAY['E4'],''),
(220,'运动会纪事',ARRAY['E4'],''),
(221,'引子·论我的精神状态',ARRAY['X1'],''),
(222,'当代xiaoziyi11精神状态良好',ARRAY['X1'],''),
(223,'圆',ARRAY['xp'],''),
(224,'人类文明有他算是凶多吉少了',ARRAY['X1'],''),
(225,'月光下的一天',ARRAY['X1'],''),
(226,'都怪ZYC',ARRAY['X1'],''),
(227,'人类文明有他算是凶多吉少了2.0',ARRAY['X1'],''),
(228,'182F条约',ARRAY['X1'],''),
(229,'人类文明有他算是凶多吉少了3.0',ARRAY['X1'],''),
(230,'人类文明有他算是凶多吉少了4.0',ARRAY['X1'],''),
(231,'10月16时补充',ARRAY['X1'],''),
(232,'好诗·其九',ARRAY['舍'],''),
(233,'好诗·其十',ARRAY['舍'],''),
(234,'好诗·其十一',ARRAY['舍'],''),
(235,'精品短片文言文其一',ARRAY['舍'],''),
(236,'精品短片文言文其2',ARRAY['舍'],''),
(237,'移山记',ARRAY['熊'],''),
(238,'高档封面出版社九月二十日电',ARRAY['zw'],''),
(239,'人类文明有他算是凶多吉少了5.0',ARRAY['X1'],''),
(240,'关于“存在即合理”',ARRAY['嘎'],''),
(241,'狂艹集·專制',ARRAY['大'],''),
(242,'TA的故事（二）',ARRAY['大'],''),
(243,'三社联办报（1）',ARRAY['大'],''),
(244,'论藏经洞',ARRAY['舍'],''),
(245,'精品短片文言文其3',ARRAY['舍'],''),
(246,'嫑贩剑，有好处',ARRAY['小π'],''),
(247,'《刘伶戒9》续',ARRAY['大'],''),
(248,'怒发冲冠',ARRAY['嘎'],''),
(249,'克经',ARRAY['大'],''),
(250,'纽斯（三）',ARRAY['大'],''),
(251,'纽斯（四）',ARRAY['大'],''),
(252,'纪念牢蒋诞辰136周年与汪兆铭',ARRAY['熊'],''),
(253,'赠“烟瘾大”同志',ARRAY['熊'],''),
(254,'最新科学研究北极篇',ARRAY['舍'],''),
(255,'论文章的分类',ARRAY['舍'],''),
(256,'论棍木',ARRAY['舍'],''),
(257,'滚木',ARRAY['舍'],''),
(258,'偶像',ARRAY['大'],''),
(259,'赠粽子',ARRAY['熊'],''),
(260,'新盲人摸象',ARRAY['熊'],''),
(261,'精短小说集·先自管',ARRAY['嘎'],'不予登记'),
(262,'锚诗·（一）',ARRAY['大'],''),
(263,'精短小说集·扣字眼',ARRAY['嘎'],''),
(264,'林中有奇熊',ARRAY['舍'],''),
(265,'谷景',ARRAY['大'],''),
(266,'精短小说集·要反思',ARRAY['嘎'],''),
(267,'精短小说集·你给我',ARRAY['嘎'],''),
(268,'林中有奇熊（其二）',ARRAY['舍'],''),
(269,'罪',ARRAY['嘎'],''),
(270,'Coder',ARRAY['大'],''),
(271,'牢骚',ARRAY['嘎'],''),
(272,'盲象摸人',ARRAY['舍'],''),
(273,'放大镜',ARRAY['嘎'],''),
(274,'炼金III',ARRAY['嘎'],''),
(275,'科幻文言文（二）',ARRAY['舍'],'')
on conflict (qmid) do nothing;

-- ========== 4. 让后台授权函数接受 qm_editor ==========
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

grant execute on function public.admin_set_permission(uuid, text, boolean) to authenticated;

notify pgrst, 'reload schema';

-- ########## supabase-comments.sql  ##########
-- 文章评论系统：post_comments 表 + RLS + 读取/添加/删除 RPC（可重复执行，幂等）
-- 支持数据库投稿文章与内置文章（post_id 为文本，如 uuid 或 "1"/"2"/"3"）。
-- 公开可读；登录用户可发表；作者本人或站长可删除。

-- ========== 1. 评论表 ==========
create table if not exists public.post_comments (
  id uuid primary key default gen_random_uuid(),
  post_id text not null,
  user_id uuid not null references auth.users(id) on delete cascade,
  content text not null check (char_length(btrim(content)) between 1 and 1000),
  created_at timestamptz not null default now()
);

create index if not exists post_comments_post_idx on public.post_comments (post_id, created_at);
alter table public.post_comments enable row level security;

drop policy if exists post_comments_read on public.post_comments;
create policy post_comments_read on public.post_comments
  for select to anon, authenticated using (true);

drop policy if exists post_comments_insert on public.post_comments;
create policy post_comments_insert on public.post_comments
  for insert to authenticated with check (auth.uid() = user_id);

drop policy if exists post_comments_delete on public.post_comments;
create policy post_comments_delete on public.post_comments
  for delete to authenticated
  using (auth.uid() = user_id or public.is_site_owner());

grant select on public.post_comments to anon, authenticated;
grant insert, delete on public.post_comments to authenticated;

-- ========== 2. 读取评论（不暴露邮箱） ==========
create or replace function public.post_comments(p_post_id text)
returns table (
  id uuid,
  content text,
  created_at timestamptz,
  uid bigint,
  nickname text,
  avatar_url text,
  user_id uuid
)
language sql
stable
security definer
set search_path = public, auth
as $$
  select
    c.id,
    c.content,
    c.created_at,
    p.uid,
    coalesce(nullif(p.nickname, ''), nullif(split_part(u.email, '@', 1), ''), '用户')::text,
    p.avatar_url,
    c.user_id
  from public.post_comments c
  join auth.users u on u.id = c.user_id
  left join public.profiles p on p.id = c.user_id
  where c.post_id = p_post_id
  order by c.created_at asc;
$$;

grant execute on function public.post_comments(text) to anon, authenticated;

-- ========== 3. 发表评论 ==========
create or replace function public.add_post_comment(p_post_id text, p_content text)
returns uuid
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_content text;
  v_id uuid;
begin
  if auth.uid() is null then raise exception '请先登录'; end if;
  v_content := btrim(coalesce(p_content, ''));
  if char_length(v_content) < 1 then raise exception '评论不能为空'; end if;
  if char_length(v_content) > 1000 then v_content := left(v_content, 1000); end if;

  insert into public.post_comments (post_id, user_id, content)
  values (p_post_id, auth.uid(), v_content)
  returning id into v_id;
  return v_id;
end;
$$;

grant execute on function public.add_post_comment(text, text) to authenticated;

-- ========== 4. 删除评论（本人或站长） ==========
create or replace function public.delete_post_comment(p_id uuid)
returns void
language plpgsql
security definer
set search_path = public, auth
as $$
begin
  if auth.uid() is null then raise exception '请先登录'; end if;
  delete from public.post_comments
  where id = p_id
    and (user_id = auth.uid() or public.is_site_owner());
end;
$$;

grant execute on function public.delete_post_comment(uuid) to authenticated;

-- ########## AI 彩蛋：输入 template 奖励 500 积分（每人最多一次） ##########
create table if not exists public.ai_egg_claims (
  user_id uuid primary key references auth.users(id) on delete cascade,
  awarded_at timestamptz not null default now(),
  points int not null default 500
);

alter table public.ai_egg_claims enable row level security;

drop policy if exists ai_egg_claims_select_own on public.ai_egg_claims;
create policy ai_egg_claims_select_own on public.ai_egg_claims
  for select using (auth.uid() = user_id);

create or replace function public.claim_template_bonus()
returns jsonb
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_uid uuid := auth.uid();
  v_new boolean;
begin
  if v_uid is null then raise exception '请先登录'; end if;

  insert into public.ai_egg_claims (user_id, points)
  values (v_uid, 500)
  on conflict (user_id) do nothing
  returning true into v_new;

  if not coalesce(v_new, false) then
    return jsonb_build_object('ok', false, 'message', '这个彩蛋已经领取过了');
  end if;

  update public.profiles
  set points = least(coalesce(points, 0) + 500, 2147483647)
  where id = v_uid;

  if not found then
    delete from public.ai_egg_claims where user_id = v_uid;
    raise exception '用户资料不存在';
  end if;

  return jsonb_build_object('ok', true, 'points', 500, 'message', '彩蛋触发！已加 500 积分');
end;
$$;

revoke all on function public.claim_template_bonus() from public, anon;
grant execute on function public.claim_template_bonus() to authenticated;

notify pgrst, 'reload schema';
