-- Allow signed-in users to operate the verified dispensing screen.
-- Run after migrate_medicine_type_to_type.sql.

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

  -- Activation remains active until an explicit Stop Dispensing command.
  return current_state;
end;
$$;

-- The legacy function returned medicine_relay_control. PostgreSQL requires
-- dropping it before changing its return type to medicine_type.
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
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to activate a medicine';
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
  set type = requested_type, active_until = null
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
  if auth.uid() is null then
    raise exception 'You must be signed in to stop a medicine relay';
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
  if auth.uid() is null then
    raise exception 'You must be signed in to view medicine activation status';
  end if;

  return public.reset_expired_medicine_type();
end;
$$;

grant execute on function public.activate_medicine_type(text) to authenticated;
grant execute on function public.stop_medicine_relay(text) to authenticated;
grant execute on function public.get_medicine_type_status() to authenticated;

-- Remove the old automatic-expiration job if it was created by an earlier
-- version of the schema.
do $$
begin
  if exists (select 1 from pg_extension where extname = 'pg_cron') then
    perform cron.unschedule('medicine-type-expiration-cleanup');
  end if;
exception when others then
  null;
end;
$$;
