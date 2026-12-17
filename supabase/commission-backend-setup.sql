-- PRATYUSH SKILLPRENEUR: referral commission ledger and payout backend
-- Run AFTER admin-approval-setup.sql and student-referral-setup.sql.
-- This migration creates database-side commission records only.
-- Actual bank/UPI transfers remain manual and must be confirmed by an admin.

create extension if not exists pgcrypto;

create table if not exists public.commission_enrollments (
  id uuid primary key default gen_random_uuid(),
  enrolled_student_id uuid not null unique references public.student_profiles(id) on delete restrict,
  package_name text not null,
  package_price numeric(12,2) not null check (package_price > 0),
  company_share_rate numeric(5,2) not null default 30.00 check (company_share_rate = 30.00),
  company_share_amount numeric(12,2) not null,
  verified_at timestamptz not null default now(),
  created_at timestamptz not null default now()
);

create table if not exists public.commission_ledger (
  id uuid primary key default gen_random_uuid(),
  enrollment_id uuid not null references public.commission_enrollments(id) on delete restrict,
  enrolled_student_id uuid not null references public.student_profiles(id) on delete restrict,
  beneficiary_student_id uuid not null references public.student_profiles(id) on delete restrict,
  level smallint not null check (level in (1,2)),
  commission_rate numeric(5,2) not null check (
    (level = 1 and commission_rate = 60.00) or
    (level = 2 and commission_rate = 10.00)
  ),
  gross_commission numeric(12,2) not null check (gross_commission >= 0),
  tds_rate numeric(5,2) not null default 2.00 check (tds_rate = 2.00),
  tds_amount numeric(12,2) not null,
  platform_fee_rate numeric(5,2) not null default 3.00 check (platform_fee_rate = 3.00),
  platform_fee_amount numeric(12,2) not null,
  net_payout numeric(12,2) not null,
  payout_status text not null default 'pending'
    check (payout_status in ('pending','approved','paid','rejected')),
  payout_utr text,
  payout_note text,
  approved_by uuid references auth.users(id),
  approved_at timestamptz,
  paid_by uuid references auth.users(id),
  paid_at timestamptz,
  created_at timestamptz not null default now(),
  unique (enrolled_student_id, beneficiary_student_id, level),
  check (beneficiary_student_id <> enrolled_student_id),
  check (tds_amount = round(gross_commission * tds_rate / 100, 2)),
  check (platform_fee_amount = round(gross_commission * platform_fee_rate / 100, 2)),
  check (net_payout = gross_commission - tds_amount - platform_fee_amount)
);

create index if not exists commission_ledger_beneficiary_status_idx
  on public.commission_ledger(beneficiary_student_id, payout_status, created_at desc);
create index if not exists commission_ledger_enrollment_idx
  on public.commission_ledger(enrollment_id);

alter table public.commission_enrollments enable row level security;
alter table public.commission_ledger enable row level security;

drop policy if exists "Admins read commission enrollments" on public.commission_enrollments;
create policy "Admins read commission enrollments" on public.commission_enrollments
for select to authenticated
using (exists (select 1 from public.admin_users a where a.user_id = auth.uid()));

drop policy if exists "Admins read all commission ledger" on public.commission_ledger;
create policy "Admins read all commission ledger" on public.commission_ledger
for select to authenticated
using (exists (select 1 from public.admin_users a where a.user_id = auth.uid()));

drop policy if exists "Students read own commission ledger" on public.commission_ledger;
create policy "Students read own commission ledger" on public.commission_ledger
for select to authenticated
using (beneficiary_student_id = auth.uid());

-- Called only by the payment-verification trigger. Students cannot execute it directly.
create or replace function public.generate_referral_commissions()
returns trigger
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_enrollment_id uuid;
  v_sponsor_id uuid;
  v_second_sponsor_id uuid;
  v_price numeric(12,2);
  v_company_share numeric(12,2);
begin
  if new.payment_status <> 'verified'
     or new.account_status <> 'approved'
     or (tg_op = 'UPDATE' and old.payment_status = 'verified') then
    return new;
  end if;

  v_price := new.package_price;
  if v_price is null or v_price <= 0 then
    raise exception 'Cannot generate referral commissions: approved package price is missing';
  end if;

  -- Resolve the direct sponsor from the stored Sponsor ID attribution.
  if new.referral_code is not null and btrim(new.referral_code) <> '' then
    select p.id into v_sponsor_id
    from public.student_profiles p
    where upper(p.referral_id) = upper(btrim(new.referral_code))
      and p.id <> new.id
      and p.account_status = 'approved'
      and coalesce(p.is_restricted,false) = false
    limit 1;
  end if;

  -- Resolve the second-level sponsor from the direct sponsor's own referral_code.
  if v_sponsor_id is not null then
    select p.id into v_second_sponsor_id
    from public.student_profiles direct_sponsor
    join public.student_profiles p
      on upper(p.referral_id) = upper(btrim(direct_sponsor.referral_code))
    where direct_sponsor.id = v_sponsor_id
      and p.id <> new.id
      and p.id <> v_sponsor_id
      and p.account_status = 'approved'
      and coalesce(p.is_restricted,false) = false
    limit 1;
  end if;

  insert into public.commission_enrollments(
    enrolled_student_id, package_name, package_price, company_share_amount
  ) values (
    new.id, coalesce(new.package_name,'Unspecified'), v_price, round(v_price * 0.30,2)
  )
  on conflict (enrolled_student_id) do nothing
  returning id into v_enrollment_id;

  -- Existing enrollment row means this verified payment has already been processed.
  if v_enrollment_id is null then
    return new;
  end if;

  if v_sponsor_id is not null then
    insert into public.commission_ledger(
      enrollment_id, enrolled_student_id, beneficiary_student_id, level,
      commission_rate, gross_commission, tds_amount, platform_fee_amount, net_payout
    ) values (
      v_enrollment_id, new.id, v_sponsor_id, 1,
      60.00, round(v_price * 0.60,2),
      round(round(v_price * 0.60,2) * 0.02,2),
      round(round(v_price * 0.60,2) * 0.03,2),
      round(round(v_price * 0.60,2) - round(round(v_price * 0.60,2) * 0.02,2) - round(round(v_price * 0.60,2) * 0.03,2),2)
    )
    on conflict (enrolled_student_id, beneficiary_student_id, level) do nothing;
  end if;

  if v_second_sponsor_id is not null then
    insert into public.commission_ledger(
      enrollment_id, enrolled_student_id, beneficiary_student_id, level,
      commission_rate, gross_commission, tds_amount, platform_fee_amount, net_payout
    ) values (
      v_enrollment_id, new.id, v_second_sponsor_id, 2,
      10.00, round(v_price * 0.10,2),
      round(round(v_price * 0.10,2) * 0.02,2),
      round(round(v_price * 0.10,2) * 0.03,2),
      round(round(v_price * 0.10,2) - round(round(v_price * 0.10,2) * 0.02,2) - round(round(v_price * 0.10,2) * 0.03,2),2)
    )
    on conflict (enrolled_student_id, beneficiary_student_id, level) do nothing;
  end if;

  return new;
end;
$$;

drop trigger if exists generate_referral_commissions_after_payment on public.student_profiles;
create trigger generate_referral_commissions_after_payment
after insert or update of payment_status, account_status on public.student_profiles
for each row
execute function public.generate_referral_commissions();

-- Preserve Sponsor attribution submitted at signup. The registration form stores this
-- value in auth.users.raw_user_meta_data; copy it into student_profiles before validation.
create or replace function public.assign_student_sponsor_code()
returns trigger
language plpgsql
security definer
set search_path = public, auth
as $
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
$;

drop trigger if exists assign_student_sponsor_code on public.student_profiles;
create trigger assign_student_sponsor_code
before insert on public.student_profiles
for each row execute function public.assign_student_sponsor_code();

-- Backfill attribution for existing profiles created before this commission migration.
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

-- Student-facing totals. These are commission amounts, separate from the legacy manual earnings table.
create or replace function public.student_commission_summary()
returns jsonb
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_user uuid := auth.uid();
  v_result jsonb;
begin
  if v_user is null then raise exception 'Authentication required'; end if;

  select jsonb_build_object(
    'level1_gross', coalesce(sum(gross_commission) filter(where level=1),0),
    'level2_gross', coalesce(sum(gross_commission) filter(where level=2),0),
    'gross_total', coalesce(sum(gross_commission),0),
    'tds_total', coalesce(sum(tds_amount),0),
    'platform_fee_total', coalesce(sum(platform_fee_amount),0),
    'net_total', coalesce(sum(net_payout),0),
    'pending_net', coalesce(sum(net_payout) filter(where payout_status='pending'),0),
    'approved_net', coalesce(sum(net_payout) filter(where payout_status='approved'),0),
    'paid_net', coalesce(sum(net_payout) filter(where payout_status='paid'),0),
    'rejected_net', coalesce(sum(net_payout) filter(where payout_status='rejected'),0)
  ) into v_result
  from public.commission_ledger
  where beneficiary_student_id = v_user;

  return v_result;
end;
$$;

-- Admin payout queue with student and enrollment details.
create or replace function public.admin_list_commission_payouts(p_status text default 'all')
returns setof jsonb
language plpgsql
security definer
set search_path = public, auth
as $$
begin
  if not exists(select 1 from public.admin_users where user_id=auth.uid()) then
    raise exception 'Admin access required';
  end if;
  if p_status not in ('all','pending','approved','paid','rejected') then
    raise exception 'Invalid payout status filter';
  end if;

  return query
  select jsonb_build_object(
    'commission_id', l.id,
    'beneficiary_student_id', l.beneficiary_student_id,
    'beneficiary_name', beneficiary.full_name,
    'beneficiary_email', beneficiary.email,
    'beneficiary_student_code', beneficiary.student_id,
    'enrolled_student_id', l.enrolled_student_id,
    'enrolled_student_name', enrolled.full_name,
    'package_name', e.package_name,
    'package_price', e.package_price,
    'level', l.level,
    'gross_commission', l.gross_commission,
    'tds_amount', l.tds_amount,
    'platform_fee_amount', l.platform_fee_amount,
    'net_payout', l.net_payout,
    'payout_status', l.payout_status,
    'payout_utr', l.payout_utr,
    'payout_note', l.payout_note,
    'created_at', l.created_at,
    'approved_at', l.approved_at,
    'paid_at', l.paid_at
  )
  from public.commission_ledger l
  join public.commission_enrollments e on e.id=l.enrollment_id
  join public.student_profiles beneficiary on beneficiary.id=l.beneficiary_student_id
  join public.student_profiles enrolled on enrolled.id=l.enrolled_student_id
  where p_status='all' or l.payout_status=p_status
  order by l.created_at desc;
end;
$$;

-- Admin approval / rejection / paid confirmation. "paid" requires an actual transfer UTR.
create or replace function public.admin_update_commission_payout(
  p_commission_id uuid,
  p_status text,
  p_utr text default null,
  p_note text default null
)
returns jsonb
language plpgsql
security definer
set search_path = public, auth
as $$
declare
  v_row public.commission_ledger%rowtype;
begin
  if not exists(select 1 from public.admin_users where user_id=auth.uid()) then
    raise exception 'Admin access required';
  end if;
  if p_status not in ('approved','paid','rejected') then
    raise exception 'Invalid payout status';
  end if;

  select * into v_row
  from public.commission_ledger
  where id=p_commission_id
  for update;

  if not found then raise exception 'Commission record not found'; end if;
  if v_row.payout_status='paid' then raise exception 'Paid commission cannot be changed'; end if;
  if p_status='paid' and (v_row.payout_status <> 'approved' or nullif(btrim(p_utr),'') is null) then
    raise exception 'Approve the payout first and provide the actual transfer UTR before marking it paid';
  end if;
  if p_status='approved' and v_row.payout_status <> 'pending' then
    raise exception 'Only pending payouts can be approved';
  end if;
  if p_status='rejected' and v_row.payout_status not in ('pending','approved') then
    raise exception 'This payout cannot be rejected in its current state';
  end if;

  update public.commission_ledger
  set payout_status=p_status,
      payout_utr=case when p_status='paid' then btrim(p_utr) else payout_utr end,
      payout_note=coalesce(nullif(btrim(p_note),''),payout_note),
      approved_by=case when p_status='approved' then auth.uid() else approved_by end,
      approved_at=case when p_status='approved' then now() else approved_at end,
      paid_by=case when p_status='paid' then auth.uid() else paid_by end,
      paid_at=case when p_status='paid' then now() else paid_at end
  where id=p_commission_id;

  return jsonb_build_object('success',true,'commission_id',p_commission_id,'status',p_status);
end;
$$;

revoke all on function public.generate_referral_commissions() from public;
revoke all on function public.student_commission_summary() from public;
revoke all on function public.admin_list_commission_payouts(text) from public;
revoke all on function public.admin_update_commission_payout(uuid,text,text,text) from public;

grant execute on function public.student_commission_summary() to authenticated;
grant execute on function public.admin_list_commission_payouts(text) to authenticated;
grant execute on function public.admin_update_commission_payout(uuid,text,text,text) to authenticated;

-- No direct client-side insert/update/delete access is granted on either ledger table.
