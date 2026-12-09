-- A creator can pin one top-level comment on each of their videos.
alter table public.videos add column pinned_comment_id uuid references public.comments on delete set null;
grant update (pinned_comment_id) on public.videos to authenticated;

create or replace function public.check_pinned_comment()
returns trigger
language plpgsql
set search_path = ''
as $$
begin
  if new.pinned_comment_id is not null and new.pinned_comment_id is distinct from old.pinned_comment_id and not exists (
    select 1 from public.comments c
    where c.id = new.pinned_comment_id and c.video_id = new.id and c.parent_id is null
  ) then
    raise exception 'can only pin a top-level comment on this video';
  end if;
  return new;
end;
$$;
create trigger videos_check_pin before update of pinned_comment_id on public.videos for each row execute function public.check_pinned_comment();
