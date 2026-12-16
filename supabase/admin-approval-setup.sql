-- Pratyush Skillpreneur: admin approval foundation
-- Run once in Supabase SQL Editor AFTER creating the admin Auth user.
create extension if not exists pgcrypto;

create table if not exists public.admin_users (
  user_id uuid primary key references auth.users(id) on delete cascade,
  email text not null unique,
  created_at timestamptz not null default now()
);

insert into public.admin_users(user_id,email)
select id,email from auth.users
where lower(email) = lower('pramodmisal963@gmail.com')
on conflict (user_id) do update set email=excluded.email;

alter table public.student_profiles
  add column if not exists account_status text not null default 'pending_payment',
  add column if not exists package_name text,
  add column if not exists package_price numeric(10,2),
  add column if not exists payment_status text not null default 'not_submitted',
  add column if not exists payment_utr text,
  add column if not exists student_id text unique,
  add column if not exists admin_note text,
  add column if not exists approved_at timestamptz;

alter table public.student_profiles
  drop constraint if exists student_profiles_account_status_check;
alter table public.student_profiles
  add constraint student_profiles_account_status_check
  check (account_status in ('pending_payment','pending_approval','approved','rejected'));

alter table public.student_profiles
  drop constraint if exists student_profiles_payment_status_check;
alter table public.student_profiles
  add constraint student_profiles_payment_status_check
  check (payment_status in ('not_submitted','pending','verified','rejected'));

create sequence if not exists public.student_id_seq start 100001;

alter table public.admin_users enable row level security;
drop policy if exists "Admins can read own admin record" on public.admin_users;
create policy "Admins can read own admin record" on public.admin_users
for select to authenticated using (user_id = auth.uid());

alter table public.student_profiles enable row level security;
drop policy if exists "Admins can view all student profiles" on public.student_profiles;
create policy "Admins can view all student profiles" on public.student_profiles
for select to authenticated using (
  exists(select 1 from public.admin_users a where a.user_id=auth.uid())
);
drop policy if exists "Students can read own profile" on public.student_profiles;
create policy "Students can read own profile" on public.student_profiles
for select to authenticated using (id=auth.uid());

create or replace function public.admin_review_student(
  p_user_id uuid,
  p_approve boolean,
  p_note text default null
) returns jsonb
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_student_id text;
begin
  if not exists(select 1 from public.admin_users where user_id=auth.uid()) then
    raise exception 'Admin access required';
  end if;

  if p_approve then
    v_student_id := 'PRSTU' || lpad(nextval('public.student_id_seq')::text, 6, '0');
    update public.student_profiles
       set account_status='approved',
           payment_status='verified',
           student_id=coalesce(student_id,v_student_id),
           referral_id=coalesce(referral_id,'PR'||lpad((floor(random()*900000+100000))::text,6,'0')),
           admin_note=p_note,
           approved_at=now(),
           updated_at=now()
     where id=p_user_id and payment_status='pending';
  else
    update public.student_profiles
       set account_status='rejected',
           payment_status='rejected',
           admin_note=p_note,
           updated_at=now()
     where id=p_user_id and payment_status='pending';
  end if;

  if not found then
    raise exception 'No pending payment record found for this student';
  end if;
  return jsonb_build_object('success',true,'approved',p_approve);
end;
$$;

revoke all on function public.admin_review_student(uuid,boolean,text) from public;
grant execute on function public.admin_review_student(uuid,boolean,text) to authenticated;

-- Students can submit/update only their own payment reference.
drop policy if exists "Students submit own payment reference" on public.student_profiles;
create policy "Students submit own payment reference" on public.student_profiles
for update to authenticated
using (id=auth.uid())
with check (id=auth.uid());


-- Prevent students from changing approval, payment verification, or issued-ID fields directly.
create or replace function public.protect_student_approval_fields()
returns trigger language plpgsql security definer set search_path=public,auth as $$
begin
  if auth.uid() = old.id
     and not exists(select 1 from public.admin_users where user_id=auth.uid())
     and (
       new.account_status is distinct from old.account_status or
       new.payment_status is distinct from old.payment_status or
       new.student_id is distinct from old.student_id or
       new.approved_at is distinct from old.approved_at or
       new.admin_note is distinct from old.admin_note or
       new.referral_id is distinct from old.referral_id
     ) then
    raise exception 'Approval and student ID fields can only be changed by an administrator';
  end if;
  return new;
end;
$$;
drop trigger if exists protect_student_approval_fields on public.student_profiles;
create trigger protect_student_approval_fields
before update on public.student_profiles
for each row execute function public.protect_student_approval_fields();
