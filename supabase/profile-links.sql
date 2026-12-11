-- Links on profiles (YouTube, Instagram, ...): up to 5 web addresses, each 200 characters at most.
create or replace function public.valid_profile_links(links text[]) returns boolean
language sql immutable set search_path = '' as $$
  select cardinality(links) <= 5
     and coalesce(bool_and(l ~ '^https?://[^\s<>"]{3,192}$'), true)
  from unnest(links) as l
$$;
alter table public.profiles add column if not exists links text[] not null default '{}';
alter table public.profiles drop constraint if exists profiles_links_check;
alter table public.profiles add constraint profiles_links_check check (public.valid_profile_links(links));
grant insert (links), update (links) on public.profiles to authenticated;
