-- Comment likes and dislikes, YouTube style: likes are counted on the comment, dislikes stay private.
create table public.comment_votes (
  comment_id uuid not null references public.comments on delete cascade,
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  value smallint not null check (value in (-1, 1)),
  created_at timestamptz not null default now(),
  primary key (comment_id, user_id)
);
create index comment_votes_user_idx on public.comment_votes (user_id);
alter table public.comment_votes enable row level security;
create policy "read own votes" on public.comment_votes for select to authenticated using (user_id = (select auth.uid()));
create policy "vote as yourself" on public.comment_votes for insert to authenticated with check (user_id = (select auth.uid()));
create policy "change own vote" on public.comment_votes for update to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy "remove own vote" on public.comment_votes for delete to authenticated using (user_id = (select auth.uid()));
revoke all on public.comment_votes from anon;
revoke update on public.comment_votes from authenticated;
grant update (value) on public.comment_votes to authenticated;

-- Like count kept on the comment so it arrives with the comment (and over realtime).
alter table public.comments add column likes integer not null default 0;

create or replace function public.count_comment_likes()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  delta int := 0;
  cid uuid := coalesce(new.comment_id, old.comment_id);
begin
  if tg_op in ('INSERT', 'UPDATE') and new.value = 1 then delta := delta + 1; end if;
  if tg_op in ('DELETE', 'UPDATE') and old.value = 1 then delta := delta - 1; end if;
  if delta <> 0 then
    update public.comments set likes = greatest(likes + delta, 0) where id = cid;
  end if;
  return null;
end;
$$;
revoke all on function public.count_comment_likes() from public, anon, authenticated;
create trigger comment_votes_count after insert or update or delete on public.comment_votes
  for each row execute function public.count_comment_likes();

-- New rows can only set the columns people actually write; counters, hearts, read receipts and moderation fields stay server-side.
revoke insert on public.comments from anon, authenticated;
grant insert (video_id, user_id, body, parent_id, reply_to) on public.comments to authenticated;
revoke insert on public.videos from anon, authenticated;
grant insert (user_id, title, description, storage_path, poster_path, sound_id) on public.videos to authenticated;
revoke insert on public.messages from anon, authenticated;
grant insert (sender_id, recipient_id, body, video_id) on public.messages to authenticated;
