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
