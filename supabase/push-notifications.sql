-- Phone notifications (Web Push).
-- Each device that turns notifications on saves its push address here. Nobody reads the table directly;
-- the app saves/removes its own row through the two functions below, and the push-send edge function
-- (service role) reads it to deliver.

create extension if not exists pg_net with schema extensions;

create table if not exists public.push_subscriptions (
  endpoint text primary key check (endpoint ~ '^https://' and length(endpoint) < 1000),
  user_id uuid not null references auth.users on delete cascade,
  p256dh text not null check (length(p256dh) < 200),
  auth text not null check (length(auth) < 100),
  created_at timestamptz not null default now()
);
create index if not exists push_subscriptions_user on public.push_subscriptions (user_id);
alter table public.push_subscriptions enable row level security;
revoke all on public.push_subscriptions from anon, authenticated;

-- Saves this device for the signed-in account (a device that switched accounts moves to the new one).
create or replace function public.save_push_subscription(p_endpoint text, p_p256dh text, p_auth text)
returns void language plpgsql security definer set search_path = '' as $$
begin
  if auth.uid() is null then raise exception 'Sign in first'; end if;
  insert into public.push_subscriptions (endpoint, user_id, p256dh, auth)
  values (p_endpoint, auth.uid(), p_p256dh, p_auth)
  on conflict (endpoint) do update set user_id = auth.uid(), p256dh = excluded.p256dh, auth = excluded.auth, created_at = now();
  -- Keep the 10 most recent devices per account.
  delete from public.push_subscriptions s where s.user_id = auth.uid() and s.endpoint in (
    select endpoint from public.push_subscriptions where user_id = auth.uid() order by created_at desc offset 10);
end $$;

create or replace function public.remove_push_subscription(p_endpoint text)
returns void language sql security definer set search_path = '' as $$
  delete from public.push_subscriptions where endpoint = p_endpoint and user_id = auth.uid();
$$;
revoke execute on function public.save_push_subscription(text, text, text) from public, anon;
revoke execute on function public.remove_push_subscription(text) from public, anon;
grant execute on function public.save_push_subscription(text, text, text) to authenticated;
grant execute on function public.remove_push_subscription(text) to authenticated;

-- New activity or DM -> ask the push-send edge function to deliver it, only if the person has a device on.
-- The shared secret lives in Vault (name: push_hook_secret). Failures are logged to push_errors, never raised.
create table if not exists public.push_errors (at timestamptz not null default now(), err text);
alter table public.push_errors enable row level security;
revoke all on public.push_errors from anon, authenticated;

create or replace function public.push_on_insert() returns trigger
language plpgsql security definer set search_path = '' as $$
declare target uuid; secret text; rec jsonb := to_jsonb(new);
begin
  -- messages has recipient_id, notifications has user_id; read through jsonb so either table works.
  target := coalesce(rec->>'recipient_id', rec->>'user_id')::uuid;
  if target is null or not exists (select 1 from public.push_subscriptions where user_id = target) then return new; end if;
  select decrypted_secret into secret from vault.decrypted_secrets where name = 'push_hook_secret';
  perform net.http_post(
    url := 'https://vnserqkirzpuxnnqmouc.supabase.co/functions/v1/push-send',
    body := jsonb_build_object('table', tg_table_name, 'record', rec),
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', coalesce(secret, ''))
  );
  return new;
exception when others then
  -- A failed push must never block the like, comment or DM itself; keep the reason for debugging.
  insert into public.push_errors (err) values (tg_table_name || ': ' || sqlstate || ' ' || sqlerrm);
  return new;
end $$;

drop trigger if exists notifications_push on public.notifications;
create trigger notifications_push after insert on public.notifications
  for each row execute function public.push_on_insert();
drop trigger if exists messages_push on public.messages;
create trigger messages_push after insert on public.messages
  for each row execute function public.push_on_insert();

-- Only the push-send edge function (service role) can read the push secrets, kept in Vault
-- as push_hook_secret and vapid_private.
create or replace function public.push_config()
returns table (hook_secret text, vapid_private text)
language sql security definer set search_path = '' as $$
  select (select decrypted_secret from vault.decrypted_secrets where name = 'push_hook_secret'),
         (select decrypted_secret from vault.decrypted_secrets where name = 'vapid_private');
$$;
revoke execute on function public.push_config() from public, anon, authenticated;
grant execute on function public.push_config() to service_role;
