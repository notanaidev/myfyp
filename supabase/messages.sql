-- Private messages. Only people who follow each other, with no block either way, can send.
create table public.messages (
  id uuid primary key default gen_random_uuid(),
  sender_id uuid not null default auth.uid() references auth.users on delete cascade,
  recipient_id uuid not null references auth.users on delete cascade,
  body text not null check (char_length(body) between 1 and 1000),
  created_at timestamptz not null default now(),
  read_at timestamptz,
  check (sender_id <> recipient_id)
);
create index messages_pair_idx on public.messages (sender_id, recipient_id, created_at);
create index messages_recipient_idx on public.messages (recipient_id, created_at);

create or replace function public.can_message(other uuid)
returns boolean
language sql
stable
security definer
set search_path = ''
as $$
  select exists (select 1 from public.follows where follower_id = auth.uid() and following_id = other)
     and exists (select 1 from public.follows where follower_id = other and following_id = auth.uid())
     and not exists (select 1 from public.blocks where (blocker_id = auth.uid() and blocked_id = other) or (blocker_id = other and blocked_id = auth.uid()));
$$;
revoke all on function public.can_message(uuid) from public, anon;
grant execute on function public.can_message(uuid) to authenticated;

alter table public.messages enable row level security;
create policy "read own messages" on public.messages for select to authenticated
  using ((select auth.uid()) in (sender_id, recipient_id));
create policy "message mutual followers" on public.messages for insert to authenticated
  with check (sender_id = (select auth.uid()) and public.can_message(recipient_id));
create policy "mark received messages read" on public.messages for update to authenticated
  using (recipient_id = (select auth.uid())) with check (recipient_id = (select auth.uid()));
revoke all on public.messages from anon;
revoke update on public.messages from authenticated;
grant update (read_at) on public.messages to authenticated;

-- Slow down floods: at most 30 messages a minute per sender.
create or replace function public.messages_rate_limit()
returns trigger
language plpgsql
security definer
set search_path = ''
as $$
begin
  if (select count(*) from public.messages where sender_id = new.sender_id and created_at > now() - interval '1 minute') >= 30 then
    raise exception 'slow down';
  end if;
  return new;
end;
$$;
revoke all on function public.messages_rate_limit() from public, anon, authenticated;
create trigger messages_rate_limit before insert on public.messages for each row execute function public.messages_rate_limit();

alter publication supabase_realtime add table public.messages;
