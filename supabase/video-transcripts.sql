-- Auto subtitles: set by the media-upload function when it asks Cloudinary to transcribe a video,
-- so each video is only sent once. Clients can read it but never write it.
alter table public.videos add column if not exists transcript_requested_at timestamptz;
