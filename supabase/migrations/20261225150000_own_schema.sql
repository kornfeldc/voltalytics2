-- Everything Voltalytics needs in the Supabase project, which it shares with other apps. All of it
-- lives in the schema "voltalytics" (listed under Project Settings > Data API > Exposed schemas).
--
-- "user" holds inverter and wallbox credentials. Who can reach it:
--   * without a login: nobody
--   * signed in (iOS app): only the own row, matched by the email of the login
--   * web server: every row, through the role "voltalytics_server". That role can reach nothing
--     outside this schema. SUPABASE_SERVER_TOKEN is a JWT for it, signed with the project's secret.
-- It can be rerun.
begin;

create schema if not exists voltalytics;

do $$ begin
  if not exists (select 1 from pg_roles where rolname = 'voltalytics_server') then
    create role voltalytics_server nologin noinherit;
  end if;
end $$;
grant voltalytics_server to authenticator;

grant usage on schema voltalytics to authenticated, service_role, voltalytics_server;

create table if not exists voltalytics."user" (
	id uuid default gen_random_uuid() not null,
	created_at timestamp with time zone default now(),
	email character varying not null,
	"solarManAppId" character varying,
	"solarManAppSecret" character varying,
	"solarManAppEmail" character varying,
	"solarManAppPw" character varying,
	"solarManIsOn" boolean default false,
	theme character varying default 'system'::character varying,
	hash character varying,
	"chargeWithExcessIsOn" boolean,
	"goEIsOn" boolean,
	"goESerial" character varying,
	"goEApiToken" character varying,
	"chargeUntilMinBattery" integer default 25,
	"solarManLastAccessToken" character varying default ''::character varying,
	"forceChargeIsOn" boolean,
	"forceChargeUnderCent" double precision,
	"forceChargeKw" double precision,
	"useAwattar" boolean,
	"solarEdgeIsOn" boolean,
	"solarEdgeApiKey" character varying,
	"solarEdgeAccountKey" character varying,
	"autoExecuteSuggestions" boolean,
	"autoTurnOffForceCharging" boolean,
	"lastForceChargeReset" timestamp without time zone,
	"carBatteryKwh" double precision,
	"carBatteryCurrentPercent" integer,
	"carBatteryTargetPercent" integer,
	"carBatteryTargetHour" integer,
	"pauseCharging" boolean default false,
	"linkedUserId" uuid,
	"manualChargeIsOn" boolean default false not null,
	"manualChargeKw" double precision,
	"manualChargeUntil" timestamp with time zone,
	"priceProvider" text default 'awattar'::text,
	"fixedPriceData" text,
	"forceChargeFrom" timestamp with time zone,
	"forceChargeUntil" timestamp with time zone,
	primary key (id),
	unique (email)
);

grant select, insert, update on voltalytics."user" to authenticated, voltalytics_server;
grant all on voltalytics."user" to service_role;

alter table voltalytics."user" enable row level security;

drop policy if exists "Own row: read" on voltalytics."user";
create policy "Own row: read" on voltalytics."user" for select to authenticated
  using (lower(email) = lower((select auth.jwt() ->> 'email')));

drop policy if exists "Own row: create" on voltalytics."user";
create policy "Own row: create" on voltalytics."user" for insert to authenticated
  with check (lower(email) = lower((select auth.jwt() ->> 'email')));

drop policy if exists "Own row: change" on voltalytics."user";
create policy "Own row: change" on voltalytics."user" for update to authenticated
  using (lower(email) = lower((select auth.jwt() ->> 'email')))
  with check (lower(email) = lower((select auth.jwt() ->> 'email')));

drop policy if exists "Web server: every row" on voltalytics."user";
create policy "Web server: every row" on voltalytics."user" to voltalytics_server
  using (true) with check (true);

-- "linkedUserId" passes charging settings on to another user and "hash" opens the automation
-- endpoint, so the apps cannot set them. Do that in the SQL Editor.
create or replace function voltalytics.user_guard_columns() returns trigger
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

drop trigger if exists user_guard_columns on voltalytics."user";
create trigger user_guard_columns before insert or update on voltalytics."user"
  for each row execute function voltalytics.user_guard_columns();

-- Linked users share their charging settings. SECURITY DEFINER because the iOS app may only
-- write its own row.
create or replace function voltalytics.sync_linked_user_settings()
 RETURNS trigger
 LANGUAGE plpgsql
 SECURITY DEFINER SET search_path = ''
AS $function$
begin
  if tg_op <> 'UPDATE' then
    return new;
  end if;

  if pg_trigger_depth() > 1 then
    return new;
  end if;

  if new."linkedUserId" is not null then
    update voltalytics."user" u
    set
      "chargeWithExcessIsOn" = new."chargeWithExcessIsOn",
      "chargeUntilMinBattery" = new."chargeUntilMinBattery",
      "forceChargeIsOn" = new."forceChargeIsOn",
      "forceChargeUnderCent" = new."forceChargeUnderCent",
      "forceChargeKw" = new."forceChargeKw",
      "autoExecuteSuggestions" = new."autoExecuteSuggestions",
      "autoTurnOffForceCharging" = new."autoTurnOffForceCharging",
      "carBatteryKwh" = new."carBatteryKwh",
      "carBatteryCurrentPercent" = new."carBatteryCurrentPercent",
      "carBatteryTargetPercent" = new."carBatteryTargetPercent",
      "carBatteryTargetHour" = new."carBatteryTargetHour",
      "pauseCharging" = new."pauseCharging",
      "manualChargeIsOn" = new."manualChargeIsOn",
      "manualChargeKw" = new."manualChargeKw",
      "manualChargeUntil" = new."manualChargeUntil"
    where u."id" = new."linkedUserId";
  end if;

  update voltalytics."user" u
  set
    "chargeWithExcessIsOn" = new."chargeWithExcessIsOn",
    "chargeUntilMinBattery" = new."chargeUntilMinBattery",
    "forceChargeIsOn" = new."forceChargeIsOn",
    "forceChargeUnderCent" = new."forceChargeUnderCent",
    "forceChargeKw" = new."forceChargeKw",
    "autoExecuteSuggestions" = new."autoExecuteSuggestions",
    "autoTurnOffForceCharging" = new."autoTurnOffForceCharging",
    "carBatteryKwh" = new."carBatteryKwh",
    "carBatteryCurrentPercent" = new."carBatteryCurrentPercent",
    "carBatteryTargetPercent" = new."carBatteryTargetPercent",
    "carBatteryTargetHour" = new."carBatteryTargetHour",
    "pauseCharging" = new."pauseCharging",
    "manualChargeIsOn" = new."manualChargeIsOn",
    "manualChargeKw" = new."manualChargeKw",
    "manualChargeUntil" = new."manualChargeUntil"
  where u."linkedUserId" = new."id"
    and u."id" <> new."id";

  return new;
end;
$function$;

drop trigger if exists trg_sync_settings_on_user on voltalytics."user";
CREATE TRIGGER trg_sync_settings_on_user AFTER UPDATE ON voltalytics."user" FOR EACH ROW WHEN (((old."chargeWithExcessIsOn" IS DISTINCT FROM new."chargeWithExcessIsOn") OR (old."chargeUntilMinBattery" IS DISTINCT FROM new."chargeUntilMinBattery") OR (old."forceChargeIsOn" IS DISTINCT FROM new."forceChargeIsOn") OR (old."forceChargeUnderCent" IS DISTINCT FROM new."forceChargeUnderCent") OR (old."forceChargeKw" IS DISTINCT FROM new."forceChargeKw") OR (old."autoExecuteSuggestions" IS DISTINCT FROM new."autoExecuteSuggestions") OR (old."autoTurnOffForceCharging" IS DISTINCT FROM new."autoTurnOffForceCharging") OR (old."carBatteryKwh" IS DISTINCT FROM new."carBatteryKwh") OR (old."carBatteryCurrentPercent" IS DISTINCT FROM new."carBatteryCurrentPercent") OR (old."carBatteryTargetPercent" IS DISTINCT FROM new."carBatteryTargetPercent") OR (old."carBatteryTargetHour" IS DISTINCT FROM new."carBatteryTargetHour") OR (old."pauseCharging" IS DISTINCT FROM new."pauseCharging") OR (old."manualChargeIsOn" IS DISTINCT FROM new."manualChargeIsOn") OR (old."manualChargeKw" IS DISTINCT FROM new."manualChargeKw") OR (old."manualChargeUntil" IS DISTINCT FROM new."manualChargeUntil"))) EXECUTE FUNCTION voltalytics.sync_linked_user_settings();

commit;
