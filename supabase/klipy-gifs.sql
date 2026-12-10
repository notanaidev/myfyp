-- GIFs picked from the KLIPY library are stored as their KLIPY URL (served from KLIPY, not copied).
alter table public.comments add column gif_url text;
alter table public.comments add constraint comments_gif_url_check
  check (gif_url is null or (gif_url ~ '^https://([a-z0-9-]+\.)*klipy\.com/' and char_length(gif_url) <= 500));
alter table public.comments drop constraint comments_body_check;
alter table public.comments add constraint comments_body_check
  check (char_length(body) <= 500 and (char_length(body) >= 1 or image_path is not null or gif_url is not null));
grant insert (gif_url) on public.comments to authenticated;
