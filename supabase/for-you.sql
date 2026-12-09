-- Videos shared in DMs.
alter table public.messages add column video_id uuid references public.videos on delete set null;

-- How much of each video a signed-in viewer watched: 1.0 = once through, 2.0 = looped once more (capped at 3).
create table public.watches (
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  video_id uuid not null references public.videos on delete cascade,
  completion real not null default 0,
  updated_at timestamptz not null default now(),
  primary key (user_id, video_id)
);
create index watches_video_id_idx on public.watches (video_id);
alter table public.watches enable row level security;
create policy "read own watches" on public.watches for select to authenticated using (user_id = (select auth.uid()));
revoke all on public.watches from anon;
revoke insert, update, delete on public.watches from authenticated;

create or replace function public.record_watch(vid uuid, frac real)
returns void
language sql
security definer
set search_path = ''
as $$
  insert into public.watches (user_id, video_id, completion)
  select auth.uid(), vid, least(greatest(coalesce(frac, 0), 0), 3)
  where auth.uid() is not null
  on conflict (user_id, video_id) do update
    set completion = greatest(public.watches.completion, excluded.completion), updated_at = now();
$$;
revoke all on function public.record_watch(uuid, real) from public, anon;
grant execute on function public.record_watch(uuid, real) to authenticated;

-- The For You feed. Each live video gets a score from:
--   engagement   likes, comments and views (log-scaled so one huge video can't swamp the feed)
--   retention    average completion across viewers, smoothed toward 0.6 until enough people watch
--   freshness    decays over days
--   you          following the creator, liking their other videos, liking the same #hashtags
--   novelty      videos you've already watched sink, fully watched ones the most
--   shuffle      a small per-session jitter so refreshing gives a different mix
-- shortcut: scores every live video on each call; fine for thousands, move to a cached score table beyond that.
create or replace function public.for_you(lim int default 10, off int default 0, seed text default '')
returns setof public.videos
language sql
stable
security definer
set search_path = ''
as $$
  with me as (select auth.uid() as id),
  liked as (
    select v.user_id as creator, lower(v.title) as title
    from public.likes l join public.videos v on v.id = l.video_id
    where l.user_id = (select id from me)
  ),
  creator_affinity as (select creator, count(*) as n from liked group by creator),
  liked_tags as (
    select distinct t[1] as tag from liked, regexp_matches(liked.title, '#([[:alnum:]_]+)', 'g') as t
  ),
  retention as (
    select video_id, count(*) as n, sum(least(completion, 1.5)) as total from public.watches group by video_id
  ),
  scored as (
    select v.id,
      (1 + ln(1 + coalesce(lk.n, 0)) + 1.5 * ln(1 + coalesce(cm.n, 0)) + 0.3 * ln(1 + v.views))
      * ((coalesce(r.total, 0) + 0.6 * 3) / (coalesce(r.n, 0) + 3) + 0.4)
      * (1 / power(1 + extract(epoch from now() - v.created_at) / 3600 / 72, 0.7))
      * case when f.follower_id is not null then 1.4 else 1 end
      * (1 + 0.25 * least(coalesce(ca.n, 0), 4))
      * (1 + 0.3 * least((select count(*) from liked_tags t where position('#' || t.tag in lower(v.title)) > 0), 3))
      * case when w.completion is null then 1 when w.completion >= 0.9 then 0.08 else 0.35 end
      * case when v.user_id = (select id from me) then 0.4 else 1 end
      * (0.85 + 0.3 * ((hashtext(v.id::text || seed) & 1023) / 1023.0))
      as score
    from public.videos v
    left join (select video_id, count(*) as n from public.likes group by video_id) lk on lk.video_id = v.id
    left join (select video_id, count(*) as n from public.comments group by video_id) cm on cm.video_id = v.id
    left join retention r on r.video_id = v.id
    left join public.follows f on f.follower_id = (select id from me) and f.following_id = v.user_id
    left join creator_affinity ca on ca.creator = v.user_id
    left join public.watches w on w.user_id = (select id from me) and w.video_id = v.id
    where v.deleted_at is null and v.hidden_at is null
      and not exists (select 1 from public.profiles p where p.id = v.user_id and p.banned_at is not null)
      and not exists (select 1 from public.blocks b where b.blocker_id = (select id from me) and b.blocked_id = v.user_id)
  )
  select v.* from scored s join public.videos v on v.id = s.id
  order by s.score desc, v.created_at desc
  limit least(greatest(lim, 1), 50) offset greatest(off, 0);
$$;
revoke all on function public.for_you(int, int, text) from public;
grant execute on function public.for_you(int, int, text) to anon, authenticated;
