-- ============================================================
-- 全量 Supabase SQL：一次执行即可（幂等）
-- 在 Supabase → SQL Editor → New query 粘贴全部内容后点 Run
-- 已按依赖顺序合并：profiles → uid → messages → submissions → search
--   → gallery → level → public → permissions → password
-- 重复执行不会破坏数据；每条建表/策略/函数都使用 if not exists / drop+create / create or replace。
-- ============================================================



-- ########## 1/10  supabase-profiles.sql  ##########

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


-- ########## 2/10  supabase-uid.sql  ##########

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


-- ########## 3/10  supabase-messages.sql  ##########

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


-- ########## 4/10  supabase-submissions.sql  ##########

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


-- ########## 5/10  supabase-search.sql  ##########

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


-- ########## 6/10  supabase-gallery.sql  ##########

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


-- ########## 7/10  supabase-level.sql  ##########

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


-- ########## 8/10  supabase-public.sql  ##########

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


-- ########## 9/10  supabase-permissions.sql  ##########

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
  permission text not null check (permission in ('home_editor', 'article_reviewer', 'title_reviewer', 'gallery_manager')),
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
  if p_permission not in ('home_editor', 'article_reviewer', 'title_reviewer', 'gallery_manager') then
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


-- ########## 10/10  supabase-password.sql  ##########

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
