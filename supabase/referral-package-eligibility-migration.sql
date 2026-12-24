-- Referral package eligibility + complete company-retention allocation.
-- Apply once in Supabase SQL Editor after the existing commission backend.
-- Starter referrers: Starter only; Professional: Starter + Professional;
-- Premium: all three. No referral code: all packages may be purchased directly.
-- Payment RPC is the authoritative enforcement point; frontend filtering is UX only.

ALTER TABLE public.commission_enrollments
  ADD COLUMN IF NOT EXISTS level_1_company_amount numeric(12,2) NOT NULL DEFAULT 0
    CHECK (level_1_company_amount >= 0);

ALTER TABLE public.commission_enrollments
  ADD COLUMN IF NOT EXISTS level_2_company_amount numeric(12,2) NOT NULL DEFAULT 0
    CHECK (level_2_company_amount >= 0);

-- Return the package names a valid sponsor is permitted to refer.
CREATE OR REPLACE FUNCTION public.referral_allowed_packages(p_referral_code text)
RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
DECLARE
  v_package text;
  v_rank integer;
  v_allowed jsonb;
BEGIN
  IF p_referral_code IS NULL OR btrim(p_referral_code) = '' THEN
    RETURN jsonb_build_object(
      'allowed_packages',
      jsonb_build_array('Starter Package','Professional Package','Premium Package')
    );
  END IF;

  SELECT lower(btrim(p.package_name))
    INTO v_package
  FROM public.student_profiles p
  WHERE upper(btrim(p.referral_id)) = upper(btrim(p_referral_code))
    AND p.account_status = 'approved'
    AND p.payment_status = 'verified'
    AND coalesce(p.is_restricted,false) = false
  LIMIT 1;

  IF v_package IS NULL THEN
    RAISE EXCEPTION 'Invalid, inactive or restricted referral code';
  END IF;

  v_rank := CASE v_package
    WHEN 'starter package' THEN 1
    WHEN 'professional package' THEN 2
    WHEN 'premium package' THEN 3
    ELSE 0
  END;

  IF v_rank = 0 THEN
    RAISE EXCEPTION 'Referrer has no valid active package';
  END IF;

  SELECT coalesce(jsonb_agg(x.package_name ORDER BY x.package_rank),'[]'::jsonb)
    INTO v_allowed
  FROM (VALUES
    ('Starter Package',1),
    ('Professional Package',2),
    ('Premium Package',3)
  ) AS x(package_name,package_rank)
  WHERE x.package_rank <= v_rank;

  RETURN jsonb_build_object('allowed_packages',v_allowed);
END;
$$;

REVOKE ALL ON FUNCTION public.referral_allowed_packages(text) FROM public;
GRANT EXECUTE ON FUNCTION public.referral_allowed_packages(text) TO anon, authenticated;

-- Authoritative payment submission validation. Existing UTR and status flow retained.
CREATE OR REPLACE FUNCTION public.student_submit_payment(
  p_package_name text,
  p_package_price numeric,
  p_payment_utr text
) RETURNS jsonb
LANGUAGE plpgsql
SECURITY DEFINER
SET search_path = public, auth
AS $$
DECLARE
  v_user uuid := auth.uid();
  v_referral_code text;
  v_referrer_package text;
  v_referrer_rank integer;
  v_selected_rank integer;
BEGIN
  IF v_user IS NULL THEN
    RAISE EXCEPTION 'Please sign in before submitting payment';
  END IF;

  SELECT referral_code
    INTO v_referral_code
  FROM public.student_profiles
  WHERE id = v_user;

  IF NOT FOUND THEN
    RAISE EXCEPTION 'Student profile not found';
  END IF;

  IF p_payment_utr IS NULL
     OR length(trim(p_payment_utr)) < 8
     OR length(trim(p_payment_utr)) > 40
     OR trim(p_payment_utr) !~ '^[A-Za-z0-9-]+$' THEN
    RAISE EXCEPTION 'Enter a valid UTR / transaction reference';
  END IF;

  v_selected_rank := CASE
    WHEN p_package_name = 'Starter Package' AND p_package_price = 1999 THEN 1
    WHEN p_package_name = 'Professional Package' AND p_package_price = 3999 THEN 2
    WHEN p_package_name = 'Premium Package' AND p_package_price = 5999 THEN 3
    ELSE 0
  END;

  IF v_selected_rank = 0 THEN
    RAISE EXCEPTION 'Invalid package or package amount';
  END IF;

  IF v_referral_code IS NOT NULL AND btrim(v_referral_code) <> '' THEN
    SELECT lower(btrim(p.package_name))
      INTO v_referrer_package
    FROM public.student_profiles p
    WHERE upper(btrim(p.referral_id)) = upper(btrim(v_referral_code))
      AND p.account_status = 'approved'
      AND p.payment_status = 'verified'
      AND coalesce(p.is_restricted,false) = false
    LIMIT 1;

    v_referrer_rank := CASE v_referrer_package
      WHEN 'starter package' THEN 1
      WHEN 'professional package' THEN 2
      WHEN 'premium package' THEN 3
      ELSE 0
    END;

    IF v_referrer_rank = 0 THEN
      RAISE EXCEPTION 'Referral code is invalid or referrer is not eligible';
    END IF;

    IF v_selected_rank > v_referrer_rank THEN
      RAISE EXCEPTION 'This referrer is not eligible to refer the selected package. Please choose an allowed package.';
    END IF;
  END IF;

  PERFORM set_config('app.student_payment_submission','on',true);

  UPDATE public.student_profiles
  SET package_name = p_package_name,
      package_price = p_package_price,
      payment_utr = trim(p_payment_utr),
      payment_status = 'pending',
      account_status = 'pending_approval',
      updated_at = now()
  WHERE id = v_user;

  RETURN jsonb_build_object(
    'success',true,
    'payment_status','pending',
    'package_name',p_package_name,
    'package_price',p_package_price
  );
END;
$$;

REVOKE ALL ON FUNCTION public.student_submit_payment(text,numeric,text) FROM public;
GRANT EXECUTE ON FUNCTION public.student_submit_payment(text,numeric,text) TO authenticated;

-- New verified enrollments: allocate every rupee exactly once.
-- 60% goes to Level 1 if eligible; otherwise retained by company.
-- 10% goes to Level 2 if eligible; otherwise retained by company.
-- Company base share is always 30%.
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

-- Existing trigger remains attached; only its function body is replaced.
