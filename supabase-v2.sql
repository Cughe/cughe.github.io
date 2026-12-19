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

notify pgrst, 'reload schema';
