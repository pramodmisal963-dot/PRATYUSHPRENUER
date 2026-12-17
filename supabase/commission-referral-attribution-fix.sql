-- PRATYUSH SKILLPRENEUR: Sponsor attribution compatibility fix
-- Run once in Supabase SQL Editor AFTER commission-backend-setup.sql.
-- The website signup stores the referral code in Auth user metadata.
-- This copies that code into student_profiles so the commission trigger can resolve sponsors.

create or replace function public.assign_student_sponsor_code()
returns trigger
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_code text;
begin
  if new.referral_id is null or btrim(new.referral_id) = '' then
    loop
      v_code := 'PR' || lpad((floor(random()*900000+100000))::bigint::text,6,'0');
      exit when not exists(select 1 from public.student_profiles where referral_id=v_code);
    end loop;
    new.referral_id := v_code;
  end if;

  if new.referral_code is null or btrim(new.referral_code) = '' then
    select nullif(upper(btrim(u.raw_user_meta_data->>'referral_code')),'')
      into new.referral_code
    from auth.users u
    where u.id = new.id;
  end if;

  if new.referral_code is not null and btrim(new.referral_code) <> '' then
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

-- Backfill existing profiles where the signup metadata contains a valid Sponsor ID.
update public.student_profiles p
set referral_code = upper(btrim(u.raw_user_meta_data->>'referral_code'))
from auth.users u
where u.id = p.id
  and (p.referral_code is null or btrim(p.referral_code) = '')
  and nullif(btrim(u.raw_user_meta_data->>'referral_code'),'') is not null
  and exists (
    select 1 from public.student_profiles sponsor
    where upper(sponsor.referral_id)=upper(btrim(u.raw_user_meta_data->>'referral_code'))
      and sponsor.id <> p.id
  );
