-- Student package payment submission RPC.
-- Run in Supabase SQL Editor after admin-approval-setup.sql.
create or replace function public.student_submit_payment(
 p_package_name text,
 p_package_price numeric,
 p_payment_utr text
) returns jsonb
language plpgsql
security definer
set search_path=public,auth
as $$
declare v_user uuid := auth.uid();
begin
 if v_user is null then raise exception 'Please sign in before submitting payment'; end if;
 if not exists(select 1 from public.student_profiles where id=v_user) then raise exception 'Student profile not found'; end if;
 if p_payment_utr is null or length(trim(p_payment_utr))<8 or length(trim(p_payment_utr))>40 or trim(p_payment_utr) !~ '^[A-Za-z0-9-]+$' then raise exception 'Enter a valid UTR / transaction reference'; end if;
 if not (
  (p_package_name='Starter Package' and p_package_price=1999) or
  (p_package_name='Professional Package' and p_package_price=3999) or
  (p_package_name='Premium Package' and p_package_price=5999)
 ) then raise exception 'Invalid package or package amount'; end if;
 perform set_config('app.student_payment_submission','on',true);
 update public.student_profiles
 set package_name=p_package_name,
     package_price=p_package_price,
     payment_utr=trim(p_payment_utr),
     payment_status='pending',
     account_status='pending_approval',
     updated_at=now()
 where id=v_user;
 return jsonb_build_object('success',true,'payment_status','pending');
end;
$$;
revoke all on function public.student_submit_payment(text,numeric,text) from public;
grant execute on function public.student_submit_payment(text,numeric,text) to authenticated;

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
      new.referral_id is distinct from old.referral_id
    ) then
  raise exception 'Approval and student ID fields can only be changed by an administrator';
 end if;
 return new;
end;
$$;
