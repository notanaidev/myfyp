-- Bios, and only these profile columns are editable by their owner (banned_at stays admin-only).
alter table public.profiles add column bio text check (char_length(bio) <= 160);
revoke update on public.profiles from anon, authenticated;
grant update (id, username, avatar_url, bio) on public.profiles to authenticated;

-- Creators can remove any comment on their own videos.
create policy "creators delete comments on their videos" on public.comments for delete to authenticated
  using (exists (select 1 from public.videos v where v.id = comments.video_id and v.user_id = (select auth.uid())));

-- Second admin: @starlitwonhee.
insert into public.admins (user_id) select id from public.profiles where username = 'starlitwonhee';
