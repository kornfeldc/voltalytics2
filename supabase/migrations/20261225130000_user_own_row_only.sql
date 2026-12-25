-- public."user" holds inverter and wallbox credentials. Until now the public (anon) key could read
-- and change every row. From now on:
--   * without a login: no access
--   * signed in (iOS app): only the own row, matched by the email of the login
--   * web server: service role key, not restricted
-- Run it AFTER the web app with SUPABASE_SERVICE_ROLE_KEY is live. It can be rerun.
begin;

alter table public."user" enable row level security;

drop policy if exists "Enable read access for all users" on public."user";
drop policy if exists "Enable insert for authenticated users only" on public."user";
drop policy if exists "Enable update access for all users" on public."user";

revoke all on public."user" from anon;
revoke delete, truncate, references, trigger on public."user" from authenticated;

drop policy if exists "Own row: read" on public."user";
create policy "Own row: read" on public."user" for select to authenticated
  using (lower(email) = lower((select auth.jwt() ->> 'email')));

drop policy if exists "Own row: create" on public."user";
create policy "Own row: create" on public."user" for insert to authenticated
  with check (lower(email) = lower((select auth.jwt() ->> 'email')));

drop policy if exists "Own row: change" on public."user";
create policy "Own row: change" on public."user" for update to authenticated
  using (lower(email) = lower((select auth.jwt() ->> 'email')))
  with check (lower(email) = lower((select auth.jwt() ->> 'email')));

-- "linkedUserId" passes charging settings on to another user and "hash" opens the automation
-- endpoint, so the apps cannot set them. Do that in the SQL Editor.
create or replace function public.user_guard_columns() returns trigger
language plpgsql set search_path = '' as $$
begin
  if current_user not in ('anon', 'authenticated') then
    return new;
  end if;
  if tg_op = 'INSERT' then
    if new."linkedUserId" is not null or new.hash is not null then
      raise exception 'linkedUserId and hash cannot be set' using errcode = '42501';
    end if;
  elsif new.id is distinct from old.id
    or new.email is distinct from old.email
    or new."linkedUserId" is distinct from old."linkedUserId"
    or new.hash is distinct from old.hash then
    raise exception 'id, email, linkedUserId and hash cannot be changed' using errcode = '42501';
  end if;
  return new;
end;
$$;

drop trigger if exists user_guard_columns on public."user";
create trigger user_guard_columns before insert or update on public."user"
  for each row execute function public.user_guard_columns();

-- The sync between linked users writes the other user's row, which the iOS app may no longer do itself.
alter function public.sync_linked_user_settings() security definer set search_path = '';

commit;
