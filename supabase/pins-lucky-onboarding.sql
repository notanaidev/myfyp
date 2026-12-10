-- Pinned videos, the Lucky button and the welcome screen.

-- Pinned videos: up to 3 per creator, shown first on their profile.
alter table public.videos add column if not exists pinned_at timestamptz;
grant update (pinned_at) on public.videos to authenticated;

create or replace function public.check_video_pin() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.pinned_at is not null and old.pinned_at is null then
    if (select count(*) from public.videos
        where user_id = new.user_id and pinned_at is not null and deleted_at is null and id <> new.id) >= 3 then
      raise exception 'You can pin up to 3 videos' using errcode = 'P0001';
    end if;
    new.pinned_at := now(); -- the server decides the time, not the client
  elsif new.pinned_at is not null then
    new.pinned_at := old.pinned_at;
  end if;
  return new;
end $$;
drop trigger if exists videos_check_video_pin on public.videos;
create trigger videos_check_video_pin before update of pinned_at on public.videos
  for each row execute function public.check_video_pin();

-- Welcome screen: the hashtags someone picked, and whether they've seen it.
alter table public.profiles add column if not exists interests text[] not null default '{}';
alter table public.profiles add column if not exists onboarded_at timestamptz;
alter table public.profiles drop constraint if exists profiles_interests_check;
alter table public.profiles add constraint profiles_interests_check check (
  cardinality(interests) <= 20
  and coalesce(length(array_to_string(interests, ' ')), 0) <= 600
  and array_to_string(interests, ' ') !~ '[#,]'
);
grant insert (interests, onboarded_at), update (interests, onboarded_at) on public.profiles to authenticated;

-- Lucky button: one random live video you haven't watched (and not one of yours).
-- `skip` holds videos already seen in this visit, for people who aren't signed in.
create or replace function public.lucky_video(skip uuid[] default '{}')
returns setof public.videos
language sql volatile security definer set search_path = '' as $$
  with me as (select auth.uid() as id),
  pool as (
    select v.* from public.videos v
    where v.deleted_at is null and v.hidden_at is null
      and v.id <> all (coalesce(skip, '{}'))
      and v.user_id is distinct from (select id from me)
      and not exists (select 1 from public.profiles p where p.id = v.user_id and p.banned_at is not null)
      and not exists (select 1 from public.blocks b where b.blocker_id = (select id from me) and b.blocked_id = v.user_id)
  )
  (select * from pool p
    where not exists (select 1 from public.watches w where w.user_id = (select id from me) and w.video_id = p.id)
    order by random() limit 1)
  union all
  -- Seen everything? Fall back to any video you haven't finished.
  (select * from pool p
    where not exists (select 1 from public.watches w where w.user_id = (select id from me) and w.video_id = p.id and w.completion >= 0.9)
    order by random() limit 1)
  limit 1;
$$;
grant execute on function public.lucky_video(uuid[]) to anon, authenticated;

-- For You: videos tagged with your picked interests rank higher.
create or replace function public.for_you(lim integer default 10, off integer default 0, seed text default ''::text)
 returns setof public.videos
 language sql stable security definer set search_path to ''
as $function$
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
  my_tags as (
    select distinct lower(t) as tag from public.profiles p, unnest(p.interests) as t where p.id = (select id from me)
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
      * (1 + 0.45 * least((select count(*) from my_tags t
          where position('#' || t.tag in lower(coalesce(v.title, '') || ' ' || coalesce(v.description, ''))) > 0), 3))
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
$function$;
