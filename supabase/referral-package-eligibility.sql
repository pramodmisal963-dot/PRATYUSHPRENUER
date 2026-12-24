-- Referral package eligibility; additive migration. Review before production.
begin;
alter table public.commission_enrollments
 add column if not exists level_1_company_amount numeric(12,2) not null default 0 check(level_1_company_amount>=0);
alter table public.commission_enrollments
 add column if not exists level_2_company_amount numeric(12,2) not null default 0 check(level_2_company_amount>=0);
create or replace function public.referral_package_rank(p_name text)
returns integer language sql immutable
set search_path=pg_catalog
as $$
 select case lower(btrim(p_name))
 when 'starter package' then 1
 when 'professional package' then 2
 when 'premium package' then 3
 else 0 end
$$;

create or replace function public.referral_allowed_packages(p_referral_code text)
returns jsonb language plpgsql stable security definer
set search_path=public,auth
as $$
declare v_rank integer;
begin
 if nullif(btrim(p_referral_code),'') is null then
  return jsonb_build_object('allowed_packages',jsonb_build_array('Starter Package','Professional Package','Premium Package'));
 end if;
 select public.referral_package_rank(p.package_name) into v_rank
 from public.student_profiles p
 where upper(btrim(p.referral_id))=upper(btrim(p_referral_code))
 and p.account_status='approved' and p.payment_status='verified'
 and coalesce(p.is_restricted,false)=false
 limit 1;
 if coalesce(v_rank,0)=0 then
  raise exception 'Referral code is invalid, inactive, or has no eligible package';
 end if;
 return jsonb_build_object('allowed_packages',
 case v_rank when 1 then jsonb_build_array('Starter Package')
 when 2 then jsonb_build_array('Starter Package','Professional Package')
 when 3 then jsonb_build_array('Starter Package','Professional Package','Premium Package') end);
end $$;
revoke all on function public.referral_allowed_packages(text) from public;
grant execute on function public.referral_allowed_packages(text) to anon,authenticated;

create or replace function public.student_submit_payment(
 p_package_name text,p_package_price numeric,p_payment_utr text)
returns jsonb language plpgsql security definer
set search_path=public,auth
as $$
declare v_user uuid:=auth.uid(); v_student public.student_profiles%rowtype;
v_sponsor public.student_profiles%rowtype;
begin
 if v_user is null then raise exception 'Please sign in'; end if;
 select * into v_student from public.student_profiles where id=v_user for update;
 if not found then raise exception 'Student profile not found'; end if;
 if v_student.account_status='approved' or v_student.payment_status in ('pending','verified') then
  raise exception 'Existing payment or approved account cannot be overwritten; contact admin for upgrades';
 end if;
 if nullif(btrim(p_payment_utr),'') is null or btrim(p_payment_utr)!~'^[A-Za-z0-9-]{8,40}$' then raise exception 'Invalid payment reference'; end if;
 if p_package_name is null or p_package_price is null or not (
 (p_package_name='Starter Package' and p_package_price=1999) or
 (p_package_name='Professional Package' and p_package_price=3999) or
 (p_package_name='Premium Package' and p_package_price=5999)) then raise exception 'Invalid package or amount'; end if;
 if nullif(btrim(v_student.referral_code),'') is not null then
  select * into v_sponsor from public.student_profiles p
  where upper(btrim(p.referral_id))=upper(btrim(v_student.referral_code))
  and p.id<>v_user and p.account_status='approved' and p.payment_status='verified'
  and coalesce(p.is_restricted,false)=false
  for share;
  if not found or public.referral_package_rank(v_sponsor.package_name)<public.referral_package_rank(p_package_name) then
   raise exception 'Referrer is not eligible to offer the selected package';
  end if;
 end if;
 perform set_config('app.student_payment_submission','on',true);
 update public.student_profiles set package_name=p_package_name,package_price=p_package_price,
 payment_utr=btrim(p_payment_utr),payment_status='pending',account_status='pending_approval',updated_at=now()
 where id=v_user;
 return jsonb_build_object('success',true,'payment_status','pending');
end $$;
revoke all on function public.student_submit_payment(text,numeric,text) from public;
grant execute on function public.student_submit_payment(text,numeric,text) to authenticated;

-- Defense in depth: even an admin approval cannot generate an ineligible direct referral.
create or replace function public.guard_referral_package_eligibility()
returns trigger language plpgsql security definer set search_path=public,auth
as $$
declare v_rank integer;
begin
 if new.account_status is distinct from 'approved' or new.payment_status is distinct from 'verified' then return new; end if;
 if public.referral_package_rank(new.package_name)=0 then raise exception 'Invalid approved package'; end if;
 if nullif(btrim(new.referral_code),'') is null then return new; end if;
 select public.referral_package_rank(p.package_name) into v_rank
 from public.student_profiles p
 where upper(btrim(p.referral_id))=upper(btrim(new.referral_code))
 and p.id<>new.id and p.account_status='approved' and p.payment_status='verified'
 and coalesce(p.is_restricted,false)=false
 for share;
 if coalesce(v_rank,0)<public.referral_package_rank(new.package_name) then
  raise exception 'Referrer is not eligible to offer the selected package';
 end if;
 return new;
end $$;
revoke all on function public.guard_referral_package_eligibility() from public;
drop trigger if exists guard_referral_package_eligibility on public.student_profiles;
create trigger guard_referral_package_eligibility
before insert or update of payment_status,account_status,package_name,referral_code
on public.student_profiles for each row execute function public.guard_referral_package_eligibility();
CREATE OR REPLACE FUNCTION public.generate_referral_commissions()
RETURNS trigger
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path TO 'public', 'auth'
AS $function$
DECLARE
  v_enrollment_id uuid;
  v_sponsor_id uuid;
  v_second_sponsor_id uuid;
  v_price numeric(12,2);
BEGIN
  IF NEW.payment_status IS DISTINCT FROM 'verified'
     OR NEW.account_status IS DISTINCT FROM 'approved' THEN
    RETURN NEW;
  END IF;

  v_price := NEW.package_price;
  IF v_price IS NULL OR v_price <= 0 THEN
    RAISE EXCEPTION 'Cannot generate referral commissions: approved package price is missing';
  END IF;

  IF NEW.referral_code IS NOT NULL AND btrim(NEW.referral_code) <> '' THEN
    SELECT p.id INTO v_sponsor_id
    FROM public.student_profiles p
    WHERE upper(p.referral_id) = upper(btrim(NEW.referral_code))
      AND p.id <> NEW.id
      AND p.account_status = 'approved'
      AND p.payment_status = 'verified'
      AND coalesce(p.is_restricted,false) = false
    LIMIT 1;
  END IF;

  IF v_sponsor_id IS NOT NULL THEN
    SELECT p.id INTO v_second_sponsor_id
    FROM public.student_profiles direct_sponsor
    JOIN public.student_profiles p
      ON upper(p.referral_id) = upper(btrim(direct_sponsor.referral_code))
    WHERE direct_sponsor.id = v_sponsor_id
      AND p.id <> NEW.id
      AND p.id <> v_sponsor_id
      AND p.account_status = 'approved'
      AND p.payment_status = 'verified'
      AND coalesce(p.is_restricted,false) = false
    LIMIT 1;
  END IF;

  INSERT INTO public.commission_enrollments(
    enrolled_student_id,
    package_name,
    package_price,
    company_share_amount,
    level_1_company_amount,
    level_2_company_amount
  ) VALUES (
    NEW.id,
    coalesce(NEW.package_name,'Unspecified'),
    v_price,
    round(v_price * 0.30,2),
    CASE WHEN v_sponsor_id IS NULL THEN round(v_price * 0.60,2) ELSE 0 END,
    CASE WHEN v_second_sponsor_id IS NULL THEN round(v_price * 0.10,2) ELSE 0 END
  )
  ON CONFLICT (enrolled_student_id) DO NOTHING
  RETURNING id INTO v_enrollment_id;

  IF v_enrollment_id IS NULL THEN
    RETURN NEW;
  END IF;

  IF v_sponsor_id IS NOT NULL THEN
    INSERT INTO public.commission_ledger(
      enrollment_id, enrolled_student_id, beneficiary_student_id, level,
      commission_rate, gross_commission, tds_amount, platform_fee_amount, net_payout
    ) VALUES (
      v_enrollment_id, NEW.id, v_sponsor_id, 1,
      60.00,
      round(v_price * 0.60,2),
      round(round(v_price * 0.60,2) * 0.02,2),
      round(round(v_price * 0.60,2) * 0.03,2),
      round(
        round(v_price * 0.60,2)
        - round(round(v_price * 0.60,2) * 0.02,2)
        - round(round(v_price * 0.60,2) * 0.03,2),2
      )
    )
    ON CONFLICT (enrolled_student_id, beneficiary_student_id, level) DO NOTHING;
  END IF;

  IF v_second_sponsor_id IS NOT NULL THEN
    INSERT INTO public.commission_ledger(
      enrollment_id, enrolled_student_id, beneficiary_student_id, level,
      commission_rate, gross_commission, tds_amount, platform_fee_amount, net_payout
    ) VALUES (
      v_enrollment_id, NEW.id, v_second_sponsor_id, 2,
      10.00,
      round(v_price * 0.10,2),
      round(round(v_price * 0.10,2) * 0.02,2),
      round(round(v_price * 0.10,2) * 0.03,2),
      round(
        round(v_price * 0.10,2)
        - round(round(v_price * 0.10,2) * 0.02,2)
        - round(round(v_price * 0.10,2) * 0.03,2),2
      )
    )
    ON CONFLICT (enrolled_student_id, beneficiary_student_id, level) DO NOTHING;
  END IF;

  RETURN NEW;
END;
$function$;


revoke all on function public.generate_referral_commissions() from public;
commit;
