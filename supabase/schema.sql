-- myfyp database: tables, the video_stats view, row-level security and the avatar bucket.
-- Rebuilt from what index.html reads and writes.

create table public.profiles (
  id uuid primary key references auth.users on delete cascade,
  username text not null unique check (username ~ '^[a-z0-9_]{3,20}$'),
  avatar_url text,
  created_at timestamptz not null default now()
);

create table public.videos (
  id uuid primary key default gen_random_uuid(),
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  title text not null check (char_length(title) between 1 and 160),
  description text check (char_length(description) <= 5000),
  storage_path text not null,
  poster_path text,
  created_at timestamptz not null default now(),
  deleted_at timestamptz
);
create index videos_created_at_idx on public.videos (created_at desc);
create index videos_user_id_idx on public.videos (user_id);

create table public.comments (
  id uuid primary key default gen_random_uuid(),
  video_id uuid not null references public.videos on delete cascade,
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  body text not null check (char_length(body) between 1 and 500),
  created_at timestamptz not null default now()
);
create index comments_video_id_idx on public.comments (video_id, created_at);
create index comments_user_id_idx on public.comments (user_id);

create table public.likes (
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  video_id uuid not null references public.videos on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, video_id)
);
create index likes_video_id_idx on public.likes (video_id);

create table public.saved (
  user_id uuid not null default auth.uid() references auth.users on delete cascade,
  video_id uuid not null references public.videos on delete cascade,
  created_at timestamptz not null default now(),
  primary key (user_id, video_id)
);
create index saved_video_id_idx on public.saved (video_id);

create table public.follows (
  follower_id uuid not null default auth.uid() references auth.users on delete cascade,
  following_id uuid not null references auth.users on delete cascade,
  created_at timestamptz not null default now(),
  primary key (follower_id, following_id),
  check (follower_id <> following_id)
);
create index follows_following_id_idx on public.follows (following_id);

create table public.blocks (
  blocker_id uuid not null default auth.uid() references auth.users on delete cascade,
  blocked_id uuid not null references auth.users on delete cascade,
  created_at timestamptz not null default now(),
  primary key (blocker_id, blocked_id),
  check (blocker_id <> blocked_id)
);
create index blocks_blocked_id_idx on public.blocks (blocked_id);

create table public.reports (
  id bigint generated always as identity primary key,
  reporter_id uuid not null default auth.uid() references auth.users on delete cascade,
  video_id uuid not null references public.videos on delete cascade,
  reason text not null check (char_length(reason) between 1 and 500),
  created_at timestamptz not null default now()
);
create index reports_reporter_id_idx on public.reports (reporter_id);
create index reports_video_id_idx on public.reports (video_id);

-- Like and comment counts per video. security_invoker keeps RLS in force.
create view public.video_stats with (security_invoker = true) as
select v.id as video_id,
  (select count(*) from public.likes l where l.video_id = v.id)::int as likes,
  (select count(*) from public.comments c where c.video_id = v.id)::int as comments
from public.videos v;

-- Row-level security
alter table public.profiles enable row level security;
alter table public.videos   enable row level security;
alter table public.comments enable row level security;
alter table public.likes    enable row level security;
alter table public.saved    enable row level security;
alter table public.follows  enable row level security;
alter table public.blocks   enable row level security;
alter table public.reports  enable row level security;

create policy "profiles are public" on public.profiles for select using (true);
create policy "create own profile" on public.profiles for insert to authenticated with check (id = (select auth.uid()));
create policy "edit own profile" on public.profiles for update to authenticated using (id = (select auth.uid())) with check (id = (select auth.uid()));

create policy "live videos are public" on public.videos for select using (deleted_at is null or user_id = (select auth.uid()));
create policy "post own videos" on public.videos for insert to authenticated
  with check (user_id = (select auth.uid())
    and storage_path like (select auth.uid())::text || '/%'
    and (poster_path is null or poster_path like (select auth.uid())::text || '/%'));
create policy "edit own videos" on public.videos for update to authenticated using (user_id = (select auth.uid())) with check (user_id = (select auth.uid()));
create policy "delete own videos" on public.videos for delete to authenticated using (user_id = (select auth.uid()));
-- Owners may only change these columns (soft delete, title, description), not file paths.
revoke update on public.videos from anon, authenticated;
grant update (title, description, deleted_at) on public.videos to authenticated;

create policy "comments are public" on public.comments for select using (true);
create policy "post own comments" on public.comments for insert to authenticated with check (user_id = (select auth.uid()));
create policy "delete own comments" on public.comments for delete to authenticated using (user_id = (select auth.uid()));

create policy "likes are public" on public.likes for select using (true);
create policy "like as self" on public.likes for insert to authenticated with check (user_id = (select auth.uid()));
create policy "unlike as self" on public.likes for delete to authenticated using (user_id = (select auth.uid()));

create policy "see own saved" on public.saved for select to authenticated using (user_id = (select auth.uid()));
create policy "save as self" on public.saved for insert to authenticated with check (user_id = (select auth.uid()));
create policy "unsave as self" on public.saved for delete to authenticated using (user_id = (select auth.uid()));

create policy "follows are public" on public.follows for select using (true);
create policy "follow as self" on public.follows for insert to authenticated with check (follower_id = (select auth.uid()));
create policy "unfollow as self" on public.follows for delete to authenticated using (follower_id = (select auth.uid()));

create policy "see own blocks" on public.blocks for select to authenticated using (blocker_id = (select auth.uid()));
create policy "block as self" on public.blocks for insert to authenticated with check (blocker_id = (select auth.uid()));
create policy "unblock as self" on public.blocks for delete to authenticated using (blocker_id = (select auth.uid()));

create policy "report as self" on public.reports for insert to authenticated with check (reporter_id = (select auth.uid()));

-- Avatar bucket (videos and covers now live on Backblaze B2)
insert into storage.buckets (id, name, public, file_size_limit, allowed_mime_types)
values ('mytube-media', 'mytube-media', true, 5242880, array['image/jpeg', 'image/png', 'image/webp']);

create policy "upload own avatar" on storage.objects for insert to authenticated
  with check (bucket_id = 'mytube-media' and (storage.foldername(name))[1] = (select auth.uid())::text);
create policy "delete own files" on storage.objects for delete to authenticated
  using (bucket_id = 'mytube-media' and (storage.foldername(name))[1] = (select auth.uid())::text);
