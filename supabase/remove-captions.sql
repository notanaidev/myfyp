-- Auto captions were removed from 4leaf; drop the two columns they used.
alter table public.videos drop column if exists transcript_requested_at;
alter table public.videos drop column if exists transcript_version;
