-- Pickleball booking demo (CLOUD side). Column names follow the hub's MySQL database
-- "pickleball_club_db", so the sync is simple later.
-- Paste the whole file in a NEW Supabase project: SQL Editor > New query > Run.

create extension if not exists btree_gist with schema extensions; -- needed for the no-overlap rule

-- ===== Tables =====
create table if not exists public.hubs (
  id      bigint generated always as identity primary key,
  name    text not null unique,
  address text not null default ''
);

create table if not exists public.courts (
  id            bigint generated always as identity primary key,
  hub_id        bigint not null references public.hubs (id) on delete cascade,
  local_id      integer,                                  -- courts.id in the hub's MySQL
  court_name    text not null,
  court_number  integer not null,
  hourly_rate   numeric(10,2) not null default 100 check (hourly_rate >= 0),
  status        text not null default 'active' check (status in ('active', 'inactive', 'maintenance')),
  display_order integer not null default 0,
  unique (hub_id, court_number)
);

create table if not exists public.bookings (
  id                  bigint generated always as identity primary key, -- MySQL: cloud_booking_id
  local_id            bigint,                                          -- MySQL: bookings.id
  booking_code        text not null unique check (char_length(booking_code) <= 30),
  customer_name       text not null check (char_length(customer_name) between 2 and 150),
  contact_number      text not null default '' check (char_length(contact_number) <= 50),
  email               text check (char_length(email) <= 150),
  group_size          integer not null default 1 check (group_size between 1 and 20),
  court_id            bigint not null references public.courts (id) on delete cascade,
  booking_date        date not null,
  start_time          time not null,
  end_time            time not null,
  duration_hours      numeric(5,2) not null check (duration_hours > 0),
  status              text not null default 'confirmed'
                      check (status in ('confirmed', 'queued', 'completed', 'cancelled', 'no_show', 'expired')),
  notes               text check (char_length(notes) <= 500),
  booking_source      text not null default 'online' check (booking_source in ('online', 'local')),
  cancelled_at        timestamptz,
  cancellation_reason text check (char_length(cancellation_reason) <= 500),
  cancellation_source text,
  created_at          timestamptz not null default now(),
  updated_at          timestamptz not null default now(),
  check (end_time > start_time)
);

-- NO DOUBLE BOOKING: the database refuses two active bookings that OVERLAP on the same court.
-- 1:00-3:00 and 2:00-4:00 overlap. 1:00-3:00 and 3:00-4:00 do not.
do $$
begin
  if not exists (select 1 from pg_constraint where conname = 'bookings_no_overlap') then
    alter table public.bookings add constraint bookings_no_overlap
      exclude using gist (
        court_id with =,
        tsrange(booking_date + start_time, booking_date + end_time) with &&
      ) where (status in ('confirmed', 'queued'));
  end if;
end $$;

-- Which signed-in staff member works at which hub
create table if not exists public.hub_staff (
  user_id uuid   not null references auth.users (id) on delete cascade,
  hub_id  bigint not null references public.hubs (id) on delete cascade,
  primary key (user_id, hub_id)
);

-- ===== Locks (Row Level Security) =====
alter table public.hubs enable row level security;
alter table public.courts enable row level security;
alter table public.bookings enable row level security;
alter table public.hub_staff enable row level security;

drop policy if exists "anyone sees hubs" on public.hubs;
create policy "anyone sees hubs" on public.hubs for select to anon, authenticated using (true);

drop policy if exists "anyone sees courts" on public.courts;
create policy "anyone sees courts" on public.courts for select to anon, authenticated using (true);

drop policy if exists "staff sees own link" on public.hub_staff;
create policy "staff sees own link" on public.hub_staff for select to authenticated using (user_id = auth.uid());

-- Customers get NO direct access to bookings (names and phone numbers stay private).
-- Staff can see and change the bookings of their own hub only.
drop policy if exists "staff reads bookings" on public.bookings;
create policy "staff reads bookings" on public.bookings for select to authenticated
  using (exists (select 1 from public.courts c join public.hub_staff s on s.hub_id = c.hub_id
                 where c.id = bookings.court_id and s.user_id = auth.uid()));

drop policy if exists "staff changes bookings" on public.bookings;
create policy "staff changes bookings" on public.bookings for update to authenticated
  using (exists (select 1 from public.courts c join public.hub_staff s on s.hub_id = c.hub_id
                 where c.id = bookings.court_id and s.user_id = auth.uid()))
  with check (exists (select 1 from public.courts c join public.hub_staff s on s.hub_id = c.hub_id
                 where c.id = bookings.court_id and s.user_id = auth.uid()));

-- ===== What customers are allowed to do: only these three functions =====
-- Opening hours of the demo: 6 AM to 10 PM. A booking is 1 or 2 hours.

-- 1. Which times are taken? (no names, no phone numbers)
create or replace function public.taken_slots(p_court bigint, p_date date)
returns table (start_time time, end_time time)
language sql security definer set search_path = ''
as $$
  select b.start_time, b.end_time from public.bookings b
  where b.court_id = p_court and b.booking_date = p_date and b.status in ('confirmed', 'queued');
$$;

-- 2. Book
create or replace function public.create_booking(
  p_court bigint, p_date date, p_start integer, p_hours integer,
  p_name text, p_phone text, p_email text, p_group integer
)
returns text
language plpgsql security definer set search_path = ''
as $$
declare
  v_now   timestamp := now() at time zone 'Asia/Manila';
  v_name  text := trim(p_name);
  v_phone text := regexp_replace(p_phone, '[^0-9]', '', 'g');
  v_email text := nullif(trim(p_email), '');
  v_code  text := 'WEB-' || upper(substr(replace(gen_random_uuid()::text, '-', ''), 1, 8));
begin
  if v_name is null or char_length(v_name) not between 2 and 150 then raise exception 'BAD_NAME'; end if;
  if v_phone is null or v_phone !~ '^09[0-9]{9}$' then raise exception 'BAD_PHONE'; end if;
  if v_email is not null and (char_length(v_email) > 150 or v_email !~ '^[^@ ]+@[^@ ]+$') then raise exception 'BAD_EMAIL'; end if;
  if p_group is null or p_group not between 1 and 20 then raise exception 'BAD_GROUP'; end if;
  if p_date is null or p_start is null or p_hours is null
     or p_hours not in (1, 2) or p_start < 6 or p_start + p_hours > 22
     or p_date > v_now::date + 14
     or p_date + make_time(p_start, 0, 0) <= v_now then
    raise exception 'BAD_TIME';
  end if;
  if not exists (select 1 from public.courts c where c.id = p_court and c.status = 'active') then
    raise exception 'BAD_COURT';
  end if;
  -- simple protection against someone filling up the whole schedule
  if (select count(*) from public.bookings b
      where b.contact_number = v_phone and b.status = 'confirmed' and b.booking_date >= v_now::date) >= 3 then
    raise exception 'TOO_MANY';
  end if;

  insert into public.bookings (court_id, booking_date, start_time, end_time, duration_hours,
                               customer_name, contact_number, email, group_size, booking_code)
  values (p_court, p_date, make_time(p_start, 0, 0), make_time(p_start + p_hours, 0, 0), p_hours,
          v_name, v_phone, v_email, p_group, v_code);
  return v_code;
exception
  when exclusion_violation then raise exception 'SLOT_TAKEN';
end;
$$;

-- 3. Cancel (needs BOTH the booking code and the phone number)
create or replace function public.cancel_booking(p_code text, p_phone text)
returns boolean
language plpgsql security definer set search_path = ''
as $$
declare
  v_now timestamp := now() at time zone 'Asia/Manila';
begin
  update public.bookings b
     set status = 'cancelled', cancelled_at = now(), cancellation_source = 'customer', updated_at = now()
   where b.booking_code = upper(trim(p_code))
     and b.contact_number = regexp_replace(p_phone, '[^0-9]', '', 'g')
     and b.booking_source = 'online'
     and b.status = 'confirmed'
     and b.booking_date + b.start_time > v_now;
  return found;
end;
$$;

revoke all on function public.taken_slots(bigint, date) from public;
revoke all on function public.create_booking(bigint, date, integer, integer, text, text, text, integer) from public;
revoke all on function public.cancel_booking(text, text) from public;
grant execute on function public.taken_slots(bigint, date) to anon, authenticated;
grant execute on function public.create_booking(bigint, date, integer, integer, text, text, text, integer) to anon, authenticated;
grant execute on function public.cancel_booking(text, text) to anon, authenticated;

-- ===== Wait list: when a time is full (MySQL later: waiting_queue, source 'online_booking') =====
create table if not exists public.waitlist (
  id             bigint generated always as identity primary key,
  court_id       bigint not null references public.courts (id) on delete cascade,
  booking_date   date not null,
  start_time     time not null,
  duration_hours numeric(5,2) not null,
  customer_name  text not null check (char_length(customer_name) between 2 and 150),
  contact_number text not null,
  group_size     integer not null default 1 check (group_size between 1 and 20),
  status         text not null default 'waiting'
                 check (status in ('waiting', 'called', 'playing', 'completed', 'cancelled', 'no_show')),
  created_at     timestamptz not null default now()
);

create unique index if not exists waitlist_once
  on public.waitlist (court_id, booking_date, start_time, contact_number) where status = 'waiting';

alter table public.waitlist enable row level security;

drop policy if exists "staff reads waitlist" on public.waitlist;
create policy "staff reads waitlist" on public.waitlist for select to authenticated
  using (exists (select 1 from public.courts c join public.hub_staff s on s.hub_id = c.hub_id
                 where c.id = waitlist.court_id and s.user_id = auth.uid()));

drop policy if exists "staff changes waitlist" on public.waitlist;
create policy "staff changes waitlist" on public.waitlist for update to authenticated
  using (exists (select 1 from public.courts c join public.hub_staff s on s.hub_id = c.hub_id
                 where c.id = waitlist.court_id and s.user_id = auth.uid()))
  with check (exists (select 1 from public.courts c join public.hub_staff s on s.hub_id = c.hub_id
                 where c.id = waitlist.court_id and s.user_id = auth.uid()));

-- Returns the customer's place in line for that court and time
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
    select 1 from public.bookings b
    where b.court_id = p_court and b.booking_date = p_date and b.status in ('confirmed', 'queued')
      and b.start_time < make_time(p_start + p_hours, 0, 0) and b.end_time > make_time(p_start, 0, 0)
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

revoke all on function public.join_waitlist(bigint, date, integer, integer, text, text, integer) from public;
grant execute on function public.join_waitlist(bigint, date, integer, integer, text, text, integer) to anon, authenticated;

-- ===== Demo data: 1 hub with 4 courts =====
insert into public.hubs (name, address) values ('Demo Pickleball Hub', 'Sample address')
on conflict (name) do nothing;

insert into public.courts (hub_id, court_name, court_number, hourly_rate, display_order)
select h.id, 'Court ' || n, n, 100, n
from public.hubs h cross join generate_series(1, 4) as n
where h.name = 'Demo Pickleball Hub'
on conflict (hub_id, court_number) do nothing;

-- ===== AFTER you create a staff user (Authentication > Users), run this line by itself,
--       with the staff email in place of the example, and without the two dashes: =====
-- insert into public.hub_staff (user_id, hub_id) select u.id, h.id from auth.users u, public.hubs h where u.email = 'staff@example.com' and h.name = 'Demo Pickleball Hub';
