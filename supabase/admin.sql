-- Moderation: admins can read and clear reports, hide videos and ban accounts.
alter table public.videos add column hidden_at timestamptz;
alter table public.profiles add column banned_at timestamptz;

create table public.admins (
  user_id uuid primary key references auth.users on delete cascade,
  created_at timestamptz not null default now()
);
alter table public.admins enable row level security;
create policy "see own admin row" on public.admins for select to authenticated using (user_id = (select auth.uid()));
revoke all on public.admins from anon;
revoke insert, update, delete on public.admins from authenticated;

create or replace function public.is_admin()
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.admins where user_id = auth.uid());
$$;
revoke all on function public.is_admin() from public;
grant execute on function public.is_admin() to anon, authenticated;

-- Hidden videos and videos by banned accounts disappear for everyone except their owner and admins.
drop policy "live videos are public" on public.videos;
create policy "live videos are public" on public.videos for select using (
  (deleted_at is null and hidden_at is null and not exists (
    select 1 from public.profiles p where p.id = videos.user_id and p.banned_at is not null))
  or user_id = (select auth.uid())
  or (select public.is_admin())
);

create policy "admins read reports" on public.reports for select to authenticated using ((select public.is_admin()));
create policy "admins clear reports" on public.reports for delete to authenticated using ((select public.is_admin()));

create or replace function public.admin_set_hidden(vid uuid, hide boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then raise exception 'admins only'; end if;
  update public.videos set hidden_at = case when hide then now() else null end where id = vid;
end;
$$;

-- Banning blocks sign-in (auth.users.banned_until), ends current sessions and hides the account's videos.
create or replace function public.admin_set_banned(uid uuid, ban boolean)
returns void
language plpgsql
security definer
set search_path = ''
as $$
begin
  if not public.is_admin() then raise exception 'admins only'; end if;
  if exists (select 1 from public.admins where user_id = uid) then raise exception 'admins cannot be banned'; end if;
  update public.profiles set banned_at = case when ban then now() else null end where id = uid;
  update auth.users set banned_until = case when ban then 'infinity'::timestamptz else null end where id = uid;
  if ban then delete from auth.sessions where user_id = uid; end if;
end;
$$;
revoke all on function public.admin_set_hidden(uuid, boolean) from public, anon;
revoke all on function public.admin_set_banned(uuid, boolean) from public, anon;
grant execute on function public.admin_set_hidden(uuid, boolean) to authenticated;
grant execute on function public.admin_set_banned(uuid, boolean) to authenticated;

-- First admin: the project owner's account.
insert into public.admins (user_id) values ('d0116f32-f464-43a9-ab43-a34519d5fe76');
