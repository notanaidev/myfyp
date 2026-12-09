-- Senders can edit their own DMs. Editing goes through this function so the
-- recipient (who may update read_at) can never change the text.
alter table public.messages add column edited_at timestamptz;

create or replace function public.edit_message(mid uuid, new_body text)
returns public.messages
language plpgsql
security definer
set search_path = ''
as $$
declare
  r public.messages;
begin
  if char_length(btrim(coalesce(new_body, ''))) not between 1 and 1000 then
    raise exception 'message must be 1 to 1000 characters';
  end if;
  update public.messages set body = btrim(new_body), edited_at = now()
  where id = mid and sender_id = auth.uid()
  returning * into r;
  if r.id is null then
    raise exception 'not your message';
  end if;
  return r;
end;
$$;
revoke all on function public.edit_message(uuid, text) from public, anon;
grant execute on function public.edit_message(uuid, text) to authenticated;
