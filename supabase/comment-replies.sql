-- Threaded replies: a reply points at its top-level comment (parent_id)
-- and at the person it answers (reply_to). Deleting a comment deletes its replies.
alter table public.comments
  add column parent_id uuid references public.comments on delete cascade,
  add column reply_to uuid references auth.users on delete set null;
create index comments_parent_id_idx on public.comments (parent_id);

-- A reply's parent must be a top-level comment on the same video.
create or replace function public.check_comment_parent()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.parent_id is not null and not exists (
    select 1 from public.comments p
    where p.id = new.parent_id and p.video_id = new.video_id and p.parent_id is null
  ) then
    raise exception 'invalid parent comment';
  end if;
  return new;
end;
$$;
create trigger comments_check_parent before insert on public.comments for each row execute function public.check_comment_parent();

alter table public.notifications drop constraint notifications_type_check;
alter table public.notifications add constraint notifications_type_check check (type in ('like', 'comment', 'follow', 'reply'));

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
    if new.reply_to is not null and new.reply_to <> new.user_id then
      insert into public.notifications (user_id, actor_id, type, video_id, body) values (new.reply_to, new.user_id, 'reply', new.video_id, left(new.body, 140));
    end if;
    select user_id into recipient from public.videos where id = new.video_id;
    if recipient is not null and recipient <> new.user_id and recipient is distinct from new.reply_to then
      insert into public.notifications (user_id, actor_id, type, video_id, body) values (recipient, new.user_id, 'comment', new.video_id, left(new.body, 140));
    end if;
  elsif tg_table_name = 'follows' then
    insert into public.notifications (user_id, actor_id, type) values (new.following_id, new.follower_id, 'follow');
  end if;
  return new;
end;
$$;

-- You can't reply to your own reply: a reply aimed at yourself is pointed at the base comment's author instead.
create or replace function public.check_comment_parent()
returns trigger
language plpgsql
set search_path = ''
as $$
declare
  author uuid;
begin
  if new.parent_id is not null then
    select p.user_id into author from public.comments p
    where p.id = new.parent_id and p.video_id = new.video_id and p.parent_id is null;
    if not found then
      raise exception 'invalid parent comment';
    end if;
    if new.reply_to = new.user_id then
      new.reply_to := author;
    end if;
  end if;
  return new;
end;
$$;
