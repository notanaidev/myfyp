-- GIF and image comments. The file lives on Cloudinary as "<user id>/c/<uuid>"; text is optional when there's an image.
alter table public.comments add column image_path text;
alter table public.comments add constraint comments_image_path_check
  check (image_path is null or image_path ~ ('^' || user_id::text || '/c/[0-9a-f-]{36}$'));
alter table public.comments drop constraint comments_body_check;
alter table public.comments add constraint comments_body_check
  check (char_length(body) <= 500 and (char_length(body) >= 1 or image_path is not null));
grant insert (image_path) on public.comments to authenticated;

-- Pictures can't be pre-screened on the free plan, so admins can remove any comment.
create policy "admins delete comments" on public.comments for delete to authenticated using ((select public.is_admin()));

-- Notifications for picture-only comments say so instead of showing an empty quote.
create or replace function public.notify()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  recipient uuid;
  preview text;
begin
  if tg_table_name = 'likes' then
    select user_id into recipient from public.videos where id = new.video_id;
    if recipient is not null and recipient <> new.user_id then
      insert into public.notifications (user_id, actor_id, type, video_id) values (recipient, new.user_id, 'like', new.video_id);
    end if;
  elsif tg_table_name = 'comments' then
    preview := left(coalesce(nullif(new.body, ''), 'sent a GIF'), 140);
    if new.reply_to is not null and new.reply_to <> new.user_id then
      insert into public.notifications (user_id, actor_id, type, video_id, body) values (new.reply_to, new.user_id, 'reply', new.video_id, preview);
    end if;
    select user_id into recipient from public.videos where id = new.video_id;
    if recipient is not null and recipient <> new.user_id and recipient is distinct from new.reply_to then
      insert into public.notifications (user_id, actor_id, type, video_id, body) values (recipient, new.user_id, 'comment', new.video_id, preview);
    end if;
  elsif tg_table_name = 'follows' then
    insert into public.notifications (user_id, actor_id, type) values (new.following_id, new.follower_id, 'follow');
  end if;
  return new;
end;
$$;
