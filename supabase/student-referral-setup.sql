-- Sponsor ID generation and referral attribution for Pratyush Skillpreneur
-- Run once in Supabase SQL Editor after admin-approval-setup.sql.

alter table public.student_profiles
  add column if not exists referral_code text;

-- Backfill a permanent Sponsor ID for existing student profiles.
do $$
declare r record; v_code text;
begin
 for r in select id from public.student_profiles where referral_id is null or btrim(referral_id)='' loop
  loop
   v_code := 'PR' || lpad((floor(random()*900000+100000))::bigint::text,6,'0');
   exit when not exists(select 1 from public.student_profiles where referral_id=v_code);
  end loop;
  update public.student_profiles set referral_id=v_code where id=r.id;
 end loop;
end $$;

create or replace function public.assign_student_sponsor_code()
returns trigger
language plpgsql
security definer
set search_path=public
as $$
declare v_code text;
begin
 -- Every student gets a unique Sponsor ID as soon as their profile is created.
 if new.referral_id is null or btrim(new.referral_id)='' then
  loop
   v_code := 'PR' || lpad((floor(random()*900000+100000))::bigint::text,6,'0');
   exit when not exists(select 1 from public.student_profiles where referral_id=v_code);
  end loop;
  new.referral_id := v_code;
 end if;

 -- referral_code stores the Sponsor ID of the referring student.
 if new.referral_code is not null and btrim(new.referral_code)<>'' then
  new.referral_code := upper(btrim(new.referral_code));
  if not exists(
   select 1 from public.student_profiles p
   where upper(p.referral_id)=new.referral_code
     and p.id is distinct from new.id
  ) then
   raise exception 'Invalid Sponsor ID. Please check the referral link or code.';
  end if;
 end if;
 return new;
end;
$$;

drop trigger if exists assign_student_sponsor_code on public.student_profiles;
create trigger assign_student_sponsor_code
before insert on public.student_profiles
for each row execute function public.assign_student_sponsor_code();

-- Keep sponsor attribution and generated Sponsor ID protected from student-side edits.
create or replace function public.protect_student_approval_fields()
returns trigger language plpgsql security definer set search_path=public,auth as $$
begin
 if auth.uid()=old.id
    and not exists(select 1 from public.admin_users where user_id=auth.uid())
    and current_setting('app.student_payment_submission',true) is distinct from 'on'
    and (
      new.account_status is distinct from old.account_status or
      new.payment_status is distinct from old.payment_status or
      new.student_id is distinct from old.student_id or
      new.approved_at is distinct from old.approved_at or
      new.admin_note is distinct from old.admin_note or
      new.referral_id is distinct from old.referral_id or
      new.referral_code is distinct from old.referral_code
    ) then
  raise exception 'Approval, Sponsor ID and referral attribution fields can only be changed by an administrator';
 end if;
 return new;
end;
$$;
