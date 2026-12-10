-- Creator hearts: the video's creator can heart any comment on it.
alter table public.comments add column hearted_at timestamptz;

alter table public.notifications drop constraint notifications_type_check;
alter table public.notifications add constraint notifications_type_check
  check (type in ('like', 'comment', 'follow', 'reply', 'heart', 'post'));

create or replace function public.heart_comment(cid uuid, hearted boolean)
returns timestamptz
language plpgsql
security definer
set search_path = ''
as $$
declare
  c public.comments;
begin
  select * into c from public.comments where id = cid;
  if c.id is null or not exists (select 1 from public.videos v where v.id = c.video_id and v.user_id = auth.uid()) then
    raise exception 'only the creator can heart comments';
  end if;
  update public.comments set hearted_at = case when hearted then coalesce(hearted_at, now()) else null end where id = cid;
  if hearted and c.hearted_at is null and c.user_id <> auth.uid() then
    insert into public.notifications (user_id, actor_id, type, video_id, body)
    values (c.user_id, auth.uid(), 'heart', c.video_id, left(c.body, 140));
  end if;
  return case when hearted then coalesce(c.hearted_at, now()) end;
end;
$$;
revoke all on function public.heart_comment(uuid, boolean) from public, anon;
grant execute on function public.heart_comment(uuid, boolean) to authenticated;

-- New-post alerts: everyone following a creator hears when they post.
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
    and not exists (select 1 from public.blocks b where b.blocker_id = f.follower_id and b.blocked_id = new.user_id);
  return null;
end;
$$;
revoke all on function public.notify_followers_of_post() from public, anon, authenticated;
create trigger videos_notify_followers after insert on public.videos for each row execute function public.notify_followers_of_post();

-- Signed-out visitors never edit comments.
revoke update on public.comments from anon;
