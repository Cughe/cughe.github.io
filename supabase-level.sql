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
