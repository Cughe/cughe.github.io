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
