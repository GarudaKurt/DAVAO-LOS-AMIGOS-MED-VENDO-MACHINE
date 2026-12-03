-- Consolidate medicine selection and relay commands into medicine_type.type.
-- Run after the existing medicine_type.sql migration.
-- 0 = idle/stop, 1..5 = the five medicine mechanisms.

alter table public.medicine_type
  add column if not exists type integer not null default 0;

-- Preserve the currently active command before removing legacy columns. This
-- is dynamic so the migration can safely be rerun after those columns were
-- already removed by a previous attempt.
do $$
begin
  if exists (
    select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name = 'medicine_type'
      and column_name = 'active_medicine_key'
  ) then
    execute $migration$
      update public.medicine_type
      set type = case
        when active_medicine_key = 'mefenamic-acid' then 1
        when active_medicine_key = 'paracetamol-biogesic' then 2
        when active_medicine_key = 'neozep' then 3
        when active_medicine_key = 'kremel-s' then 4
        when active_medicine_key = 'loperamide' then 5
        else 0
      end
      where id = '00000000-0000-0000-0000-000000000001'::uuid
    $migration$;
  elsif exists (
    select 1 from information_schema.columns
    where table_schema = 'public'
      and table_name = 'medicine_type'
      and column_name = 'mefenamic_acid'
  ) then
    execute $migration$
      update public.medicine_type
      set type = case
        when mefenamic_acid then 1
        when paracetamol_biogesic then 2
        when neozep then 3
        when kremel_s then 4
        when loperamide then 5
        else 0
      end
      where id = '00000000-0000-0000-0000-000000000001'::uuid
    $migration$;
  end if;
end;
$$;

alter table public.medicine_type
  drop constraint if exists medicine_type_type_check;

alter table public.medicine_type
  add constraint medicine_type_type_check check (type between 0 and 5);

create or replace function public.reset_expired_medicine_type()
returns public.medicine_type
language plpgsql
security definer
set search_path = public
as $$
declare
  current_state public.medicine_type%rowtype;
begin
  select * into current_state
  from public.medicine_type
  where id = '00000000-0000-0000-0000-000000000001'::uuid
  for update;

  if current_state.active_until is not null
     and current_state.active_until <= timezone('utc', now()) then
    update public.medicine_type
    set type = 0, active_until = null
    where id = current_state.id
    returning * into current_state;
  end if;

  return current_state;
end;
$$;

revoke all on function public.reset_expired_medicine_type() from public;

-- The legacy function returned medicine_relay_control. PostgreSQL does not
-- allow CREATE OR REPLACE FUNCTION to change a function's return type.
drop function if exists public.stop_medicine_relay(text);

create or replace function public.activate_medicine_type(p_medicine_key text)
returns public.medicine_type
language plpgsql
security definer
set search_path = public
as $$
declare
  current_state public.medicine_type%rowtype;
  requested_type integer;
  expires_at timestamptz := timezone('utc', now()) + interval '6 seconds';
begin
  if auth.uid() is null or not public.is_admin() then
    raise exception 'Only authorized administrators can activate a medicine';
  end if;

  requested_type := case p_medicine_key
    when 'mefenamic-acid' then 1
    when 'paracetamol-biogesic' then 2
    when 'neozep' then 3
    when 'kremel-s' then 4
    when 'loperamide' then 5
    else null
  end;

  if requested_type is null then
    raise exception 'Unknown medicine activation key';
  end if;

  select * into current_state from public.reset_expired_medicine_type();

  if current_state.type <> 0 then
    raise exception 'Another medicine is already active';
  end if;

  update public.medicine_type
  set type = requested_type, active_until = expires_at
  where id = current_state.id
  returning * into current_state;

  return current_state;
end;
$$;

create or replace function public.stop_medicine_relay(p_medicine_key text)
returns public.medicine_type
language plpgsql
security definer
set search_path = public
as $$
declare
  current_state public.medicine_type%rowtype;
  requested_type integer;
begin
  if auth.uid() is null or not public.is_admin() then
    raise exception 'Only authorized administrators can stop a medicine relay';
  end if;

  requested_type := case p_medicine_key
    when 'mefenamic-acid' then 1
    when 'paracetamol-biogesic' then 2
    when 'neozep' then 3
    when 'kremel-s' then 4
    when 'loperamide' then 5
    else null
  end;

  if requested_type is null then
    raise exception 'Unknown medicine relay key';
  end if;

  select * into current_state
  from public.medicine_type
  where id = '00000000-0000-0000-0000-000000000001'::uuid
  for update;

  if current_state.type <> requested_type then
    raise exception 'The selected medicine is not currently dispensing';
  end if;

  update public.medicine_type
  set type = 0, active_until = null
  where id = current_state.id
  returning * into current_state;

  return current_state;
end;
$$;

create or replace function public.get_medicine_type_status()
returns public.medicine_type
language plpgsql
security definer
set search_path = public
as $$
begin
  if auth.uid() is null or not public.is_admin() then
    raise exception 'Only authorized administrators can view medicine activation status';
  end if;

  return public.reset_expired_medicine_type();
end;
$$;

-- The type column is now the single source of truth. Remove legacy state only
-- after every function above has been replaced.
alter table public.medicine_type
  drop column if exists mefenamic_acid,
  drop column if exists paracetamol_biogesic,
  drop column if exists neozep,
  drop column if exists kremel_s,
  drop column if exists loperamide,
  drop column if exists active_medicine_key;

-- Remove the old per-medicine relay table and its realtime publication entry.
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and exists (
       select 1 from pg_publication_tables
       where pubname = 'supabase_realtime'
         and schemaname = 'public'
         and tablename = 'medicine_relay_control'
     ) then
    alter publication supabase_realtime drop table public.medicine_relay_control;
  end if;
end;
$$;

drop table if exists public.medicine_relay_control cascade;

alter table public.medicine_type enable row level security;

drop policy if exists "Admins view medicine activation status" on public.medicine_type;
create policy "Admins view medicine activation status" on public.medicine_type
  for select to authenticated using (public.is_admin());

revoke insert, update, delete on public.medicine_type from authenticated;
grant execute on function public.activate_medicine_type(text) to authenticated;
grant execute on function public.get_medicine_type_status() to authenticated;
grant execute on function public.stop_medicine_relay(text) to authenticated;

-- Realtime now publishes the single command row. Hardware must treat type 0,
-- invalid values, startup, and communication timeout as all-relays-off states.
do $$
begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime')
     and not exists (
       select 1 from pg_publication_tables
       where pubname = 'supabase_realtime'
         and schemaname = 'public'
         and tablename = 'medicine_type'
     ) then
    alter publication supabase_realtime add table public.medicine_type;
  end if;
end;
$$;

do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.schedule(
      'medicine-type-expiration-cleanup',
      '1 second',
      $cron$select public.reset_expired_medicine_type();$cron$
    );
  end if;
exception when duplicate_object then
  null;
end;
$$;
