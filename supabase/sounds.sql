-- videos.sound_id points at the video whose audio this one reuses; null means the video's own original sound.
-- The app plays the source's audio over the new video with a Cloudinary audio layer.
create index if not exists videos_sound_id_idx on public.videos (sound_id);

-- Always point at the original video (never a copy of a copy), and only at a live one.
create or replace function public.flatten_sound()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
declare
  root uuid;
begin
  if new.sound_id is not null then
    select coalesce(v.sound_id, v.id) into root
    from public.videos v
    where v.id = new.sound_id and v.deleted_at is null and v.hidden_at is null;
    if root is null then
      raise exception 'that sound is no longer available';
    end if;
    new.sound_id := root;
  end if;
  return new;
end;
$$;
revoke all on function public.flatten_sound() from public, anon, authenticated;
create trigger videos_flatten_sound before insert on public.videos for each row execute function public.flatten_sound();
