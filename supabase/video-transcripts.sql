-- Auto subtitles: set by the media-upload function when it asks Cloudinary to transcribe a video,
-- so each video is only sent once. Clients can read it but never write it.
alter table public.videos add column if not exists transcript_requested_at timestamptz;

-- Cloudinary only serves a transcript reliably at its versioned URL (raw/upload/v<version>/<id>.transcript),
-- so media-upload stores the version once the transcript exists. Clients read it; only the server writes it.
alter table public.videos add column if not exists transcript_version bigint;
