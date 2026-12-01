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
