-- Display names (change anytime) and usernames (change once a week).

alter table public.profiles add column if not exists display_name text;
alter table public.profiles add column if not exists username_changed_at timestamptz;
alter table public.profiles drop constraint if exists profiles_display_name_check;
alter table public.profiles add constraint profiles_display_name_check check (
  display_name is null or (char_length(display_name) between 1 and 40 and display_name !~ '[\r\n\t]' and display_name = btrim(display_name))
);
grant insert (display_name), update (display_name) on public.profiles to authenticated;

-- The server records when a username last changed; a change within 7 days of the last one is refused.
-- Picking your first username (or your first change after this ships) is always allowed.
create or replace function public.limit_username_change() returns trigger
language plpgsql security definer set search_path = '' as $$
begin
  if new.username is distinct from old.username then
    if old.username_changed_at is not null and old.username_changed_at > now() - interval '7 days' then
      raise exception 'You can change your username once a week. Next change: %',
        to_char(old.username_changed_at + interval '7 days', 'YYYY-MM-DD"T"HH24:MI:SS"Z"') using errcode = 'P0001';
    end if;
    new.username_changed_at := now();
  else
    new.username_changed_at := old.username_changed_at;
  end if;
  return new;
end $$;
drop trigger if exists profiles_limit_username_change on public.profiles;
create trigger profiles_limit_username_change before update on public.profiles
  for each row execute function public.limit_username_change();
