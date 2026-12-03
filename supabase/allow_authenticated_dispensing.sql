-- Allow signed-in users to dispense after Screen Display student verification.
-- Run this migration on projects where dispensing_system.sql was already run.

create or replace function public.dispense_medicine(
  p_student_user_id uuid,
  p_medicine_id uuid
)
returns public.dispensing_transactions
language plpgsql
security definer
set search_path = public
as $$
declare
  current_limit integer;
  used_today integer;
  student_record public.student_information%rowtype;
  medicine_record public.medicine_inventory%rowtype;
  transaction_record public.dispensing_transactions%rowtype;
begin
  if auth.uid() is null then
    raise exception 'You must be signed in to dispense medicine';
  end if;

  -- The database remains authoritative for all dispensing safeguards.
  select s.daily_limit into current_limit
  from public.dispensing_settings s
  where s.id = true
  for update;

  select * into student_record
  from public.student_information s
  where s.user_id = p_student_user_id;
  if not found then
    raise exception 'Student information was not found';
  end if;

  select count(*)::integer into used_today
  from public.dispensing_transactions t
  where t.student_user_id = p_student_user_id
    and t.local_dispense_date = (timezone('Asia/Manila', now()))::date;
  if used_today >= current_limit then
    raise exception 'The student has reached today''s dispensing limit';
  end if;

  update public.medicine_inventory
  set stock_quantity = stock_quantity - 1,
      updated_at = timezone('utc', now())
  where id = p_medicine_id
    and is_active = true
    and stock_quantity > 0
  returning * into medicine_record;
  if not found then
    raise exception 'This medicine is unavailable or out of stock';
  end if;

  insert into public.dispensing_transactions
    (student_user_id, medicine_id, student_name, grade, section, dispensed_by)
  values
    (student_record.user_id, medicine_record.id, student_record.full_name,
     student_record.grade, student_record.section, auth.uid())
  returning * into transaction_record;

  insert into public.admin_audit_logs
    (admin_user_id, action, medicine_id, transaction_id, quantity_delta, details)
  values
    (auth.uid(), 'medicine_dispensed', medicine_record.id,
     transaction_record.id, -1,
     jsonb_build_object(
       'student_user_id', student_record.user_id,
       'student_name', student_record.full_name,
       'actor_role', coalesce(auth.jwt() -> 'app_metadata' ->> 'role', 'authenticated_user')
     ));

  return transaction_record;
end;
$$;

grant execute on function public.dispense_medicine(uuid, uuid) to authenticated;
