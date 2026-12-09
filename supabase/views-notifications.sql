-- View counts and notifications (applied after schema.sql).

-- Views: a counter on each video, bumped through a function so viewers
-- can't edit anything else on the row.
alter table public.videos add column views bigint not null default 0;

create or replace function public.record_view(vid uuid)
returns void
language sql
security definer
set search_path = ''
as $$
  update public.videos set views = views + 1 where id = vid and deleted_at is null;
$$;
revoke all on function public.record_view(uuid) from public;
grant execute on function public.record_view(uuid) to anon, authenticated;

create or replace view public.video_stats with (security_invoker = true) as
select v.id as video_id,
  (select count(*) from public.likes l where l.video_id = v.id)::int as likes,
  (select count(*) from public.comments c where c.video_id = v.id)::int as comments,
  v.views
from public.videos v;

-- Notifications: written by triggers, read and marked read by the recipient.
create table public.notifications (
  id bigint generated always as identity primary key,
  user_id uuid not null references auth.users on delete cascade,
  actor_id uuid not null references auth.users on delete cascade,
  type text not null check (type in ('like', 'comment', 'follow')),
  video_id uuid references public.videos on delete cascade,
  body text,
  created_at timestamptz not null default now(),
  read_at timestamptz
);
create index notifications_user_idx on public.notifications (user_id, created_at desc);
create index notifications_actor_idx on public.notifications (actor_id);
create index notifications_video_idx on public.notifications (video_id);

alter table public.notifications enable row level security;
create policy "see own notifications" on public.notifications for select to authenticated using (user_id = (select auth.uid()));
create policy "mark own notifications read" on public.notifications for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
revoke update on public.notifications from anon, authenticated;
grant update (read_at) on public.notifications to authenticated;

create or replace function public.notify()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  recipient uuid;
begin
  if tg_table_name = 'likes' then
    select user_id into recipient from public.videos where id = new.video_id;
    if recipient is not null and recipient <> new.user_id then
      insert into public.notifications (user_id, actor_id, type, video_id) values (recipient, new.user_id, 'like', new.video_id);
    end if;
  elsif tg_table_name = 'comments' then
    select user_id into recipient from public.videos where id = new.video_id;
    if recipient is not null and recipient <> new.user_id then
      insert into public.notifications (user_id, actor_id, type, video_id, body) values (recipient, new.user_id, 'comment', new.video_id, left(new.body, 140));
    end if;
  elsif tg_table_name = 'follows' then
    insert into public.notifications (user_id, actor_id, type) values (new.following_id, new.follower_id, 'follow');
  end if;
  return new;
end;
$$;
revoke all on function public.notify() from public, anon, authenticated;

create trigger likes_notify after insert on public.likes for each row execute function public.notify();
create trigger comments_notify after insert on public.comments for each row execute function public.notify();
create trigger follows_notify after insert on public.follows for each row execute function public.notify();

-- Live updates for comments and notifications.
alter publication supabase_realtime add table public.comments, public.notifications;
