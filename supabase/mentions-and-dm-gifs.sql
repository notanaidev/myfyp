-- GIFs in DMs: like comments, a KLIPY GIF is stored as its KLIPY URL.
alter table public.messages add column gif_url text;
alter table public.messages add constraint messages_gif_url_check
  check (gif_url is null or (gif_url ~ '^https://([a-z0-9-]+\.)*klipy\.com/' and char_length(gif_url) <= 500));
grant insert (gif_url) on public.messages to authenticated;

-- @mentions in comments and captions notify the people named (up to 10 per post).
alter table public.notifications drop constraint notifications_type_check;
alter table public.notifications add constraint notifications_type_check
  check (type in ('like', 'comment', 'follow', 'reply', 'heart', 'post', 'mention'));

create or replace function public.mentioned_users(t text, actor uuid)
returns setof uuid
language sql
stable
security definer
set search_path = ''
as $$
  select p.id from public.profiles p
  where p.username in (
    select distinct lower(m[1]) from regexp_matches(coalesce(t, ''), '(?:^|[^a-zA-Z0-9_])@([a-zA-Z0-9_]{3,20})', 'g') as m limit 10
  )
  and p.id <> actor
  and not exists (select 1 from public.blocks b where b.blocker_id = p.id and b.blocked_id = actor);
$$;
revoke all on function public.mentioned_users(text, uuid) from public, anon, authenticated;

create or replace function public.notify_mentions()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  owner uuid;
begin
  if tg_table_name = 'comments' then
    select user_id into owner from public.videos where id = new.video_id;
    -- the video's creator and the person replied to already get a comment/reply notification
    insert into public.notifications (user_id, actor_id, type, video_id, body)
    select u, new.user_id, 'mention', new.video_id, left(new.body, 140)
    from public.mentioned_users(new.body, new.user_id) as u
    where u is distinct from owner and u is distinct from new.reply_to;
  else
    insert into public.notifications (user_id, actor_id, type, video_id, body)
    select u, new.user_id, 'mention', new.id, left(new.title, 140)
    from public.mentioned_users(new.title, new.user_id) as u;
  end if;
  return null;
end;
$$;
revoke all on function public.notify_mentions() from public, anon, authenticated;
create trigger comments_notify_mentions after insert on public.comments for each row execute function public.notify_mentions();
create trigger videos_notify_mentions after insert on public.videos for each row execute function public.notify_mentions();

-- Followers who are mentioned in a new post get the mention instead of a second "posted" alert.
create or replace function public.notify_followers_of_post()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  insert into public.notifications (user_id, actor_id, type, video_id, body)
  select f.follower_id, new.user_id, 'post', new.id, left(new.title, 140)
  from public.follows f
  where f.following_id = new.user_id
    and not exists (select 1 from public.blocks b where b.blocker_id = f.follower_id and b.blocked_id = new.user_id)
    and f.follower_id not in (select public.mentioned_users(new.title, new.user_id));
  return null;
end;
$$;
