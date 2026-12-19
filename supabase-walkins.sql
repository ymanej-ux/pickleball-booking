-- Walk-ins and local bookings block the online schedule too.
-- Run AFTER supabase-setup.sql: SQL Editor > New query > paste all > Run. Safe to run again.

-- Times that are busy at the hub. Only court and time: NO customer names or numbers.
create table if not exists public.busy_times (
  court_id     bigint not null references public.courts (id) on delete cascade,
  booking_date date not null,
  start_time   time not null,
  end_time     time not null,
  check (end_time > start_time)
);
alter table public.busy_times enable row level security; -- no policies: only the functions below may use it

-- The hub PC sends its full list each time; it replaces the old list of that hub
create or replace function public.set_busy_times(p_rows jsonb)
returns integer
language plpgsql security definer set search_path = ''
as $$
declare
  v_hub   bigint;
  v_count integer;
begin
  select s.hub_id into v_hub from public.hub_staff s where s.user_id = auth.uid() order by s.hub_id limit 1;
  if v_hub is null then raise exception 'NOT_STAFF'; end if;

  delete from public.busy_times b using public.courts c where c.id = b.court_id and c.hub_id = v_hub;

  insert into public.busy_times (court_id, booking_date, start_time, end_time)
  select c.id, r.booking_date, r.start_time, r.end_time
  from jsonb_to_recordset(p_rows) as r(court_number integer, booking_date date, start_time time, end_time time)
  join public.courts c on c.hub_id = v_hub and c.court_number = r.court_number;

  get diagnostics v_count = row_count;
  return v_count;
end;
$$;
revoke all on function public.set_busy_times(jsonb) from public, anon;
grant execute on function public.set_busy_times(jsonb) to authenticated;

-- The booking page now sees online bookings AND busy times
create or replace function public.taken_slots(p_court bigint, p_date date)
returns table (start_time time, end_time time)
language sql security definer set search_path = ''
as $$
  select b.start_time, b.end_time from public.bookings b
  where b.court_id = p_court and b.booking_date = p_date and b.status in ('confirmed', 'queued')
  union all
  select t.start_time, t.end_time from public.busy_times t
  where t.court_id = p_court and t.booking_date = p_date;
$$;

-- The database also refuses an online booking on a busy time
create or replace function public.refuse_busy_time()
returns trigger
language plpgsql security definer set search_path = ''
as $$
begin
  if exists (
    select 1 from public.busy_times t
    where t.court_id = new.court_id and t.booking_date = new.booking_date
      and t.start_time < new.end_time and t.end_time > new.start_time
  ) then
    raise exception using errcode = 'exclusion_violation', message = 'SLOT_TAKEN';
  end if;
  return new;
end;
$$;

drop trigger if exists bookings_refuse_busy on public.bookings;
create trigger bookings_refuse_busy before insert on public.bookings
  for each row when (new.booking_source = 'online' and new.status = 'confirmed')
  execute function public.refuse_busy_time();

-- The wait list also accepts a time that is full because of a walk-in
create or replace function public.join_waitlist(
  p_court bigint, p_date date, p_start integer, p_hours integer,
  p_name text, p_phone text, p_group integer
)
returns integer
language plpgsql security definer set search_path = ''
as $$
declare
  v_now   timestamp := now() at time zone 'Asia/Manila';
  v_name  text := trim(p_name);
  v_phone text := regexp_replace(p_phone, '[^0-9]', '', 'g');
  v_place integer;
begin
  if v_name is null or char_length(v_name) not between 2 and 150 then raise exception 'BAD_NAME'; end if;
  if v_phone is null or v_phone !~ '^09[0-9]{9}$' then raise exception 'BAD_PHONE'; end if;
  if p_group is null or p_group not between 1 and 20 then raise exception 'BAD_GROUP'; end if;
  if p_date is null or p_start is null or p_hours is null
     or p_hours not in (1, 2) or p_start < 6 or p_start + p_hours > 22
     or p_date > v_now::date + 14
     or p_date + make_time(p_start, 0, 0) <= v_now then
    raise exception 'BAD_TIME';
  end if;
  if not exists (
    select 1 from public.taken_slots(p_court, p_date) t
    where t.start_time < make_time(p_start + p_hours, 0, 0) and t.end_time > make_time(p_start, 0, 0)
  ) then
    raise exception 'NOT_FULL';
  end if;
  if (select count(*) from public.waitlist w
      where w.contact_number = v_phone and w.status = 'waiting' and w.booking_date >= v_now::date) >= 3 then
    raise exception 'TOO_MANY';
  end if;

  insert into public.waitlist (court_id, booking_date, start_time, duration_hours, customer_name, contact_number, group_size)
  values (p_court, p_date, make_time(p_start, 0, 0), p_hours, v_name, v_phone, p_group);

  select count(*) into v_place from public.waitlist w
  where w.court_id = p_court and w.booking_date = p_date and w.start_time = make_time(p_start, 0, 0) and w.status = 'waiting';
  return v_place;
exception
  when unique_violation then raise exception 'ALREADY_WAITING';
end;
$$;
