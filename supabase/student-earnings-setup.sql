-- Student earnings ledger for Pratyush Skillpreneur
-- Run this in Supabase SQL Editor. Only verified entries count toward dashboard totals.
create table if not exists public.student_earnings (
 id uuid primary key default gen_random_uuid(),
 student_user_id uuid not null references auth.users(id) on delete cascade,
 amount numeric(12,2) not null check (amount > 0),
 status text not null default 'pending' check (status in ('pending','verified','rejected')),
 source_type text not null default 'other',
 description text,
 reference_code text,
 earned_at timestamptz not null default now(),
 created_at timestamptz not null default now(),
 created_by uuid references auth.users(id)
);
create index if not exists student_earnings_student_date_idx on public.student_earnings(student_user_id,earned_at desc);
create index if not exists student_earnings_status_idx on public.student_earnings(status);
alter table public.student_earnings enable row level security;
drop policy if exists "Students read own earnings" on public.student_earnings;
create policy "Students read own earnings" on public.student_earnings
for select to authenticated using(student_user_id=auth.uid());
drop policy if exists "Admins read all earnings" on public.student_earnings;
create policy "Admins read all earnings" on public.student_earnings
for select to authenticated using(exists(select 1 from public.admin_users a where a.user_id=auth.uid()));

create or replace function public.student_earnings_summary()
returns jsonb language plpgsql security definer set search_path=public,auth as $$
declare
 v_user uuid := auth.uid();
 v_now timestamp := timezone('Asia/Kolkata',now());
 v_day_start timestamptz := (date_trunc('day',v_now) at time zone 'Asia/Kolkata');
 v_week_start timestamptz := (date_trunc('week',v_now) at time zone 'Asia/Kolkata');
 v_month_start timestamptz := (date_trunc('month',v_now) at time zone 'Asia/Kolkata');
 v_result jsonb;
begin
 if v_user is null then raise exception 'Authentication required'; end if;
 select jsonb_build_object(
  'daily',coalesce(sum(amount) filter(where earned_at>=v_day_start),0),
  'weekly',coalesce(sum(amount) filter(where earned_at>=v_week_start),0),
  'monthly',coalesce(sum(amount) filter(where earned_at>=v_month_start),0),
  'total',coalesce(sum(amount),0)
 ) into v_result
 from public.student_earnings
 where student_user_id=v_user and status='verified';
 return v_result;
end $$;

create or replace function public.admin_add_student_earning(
 p_student_user_id uuid,p_amount numeric,p_source_type text,p_description text default null,
 p_reference_code text default null,p_earned_at timestamptz default now(),p_status text default 'verified'
) returns jsonb language plpgsql security definer set search_path=public,auth as $$
declare v_id uuid;
begin
 if not exists(select 1 from public.admin_users where user_id=auth.uid()) then raise exception 'Admin access required'; end if;
 if p_amount is null or p_amount<=0 then raise exception 'Amount must be greater than zero'; end if;
 if p_status not in ('pending','verified','rejected') then raise exception 'Invalid earning status'; end if;
 if not exists(select 1 from public.student_profiles where id=p_student_user_id and account_status='approved' and coalesce(is_restricted,false)=false) then
  raise exception 'Student must be approved and unrestricted';
 end if;
 insert into public.student_earnings(student_user_id,amount,status,source_type,description,reference_code,earned_at,created_by)
 values(p_student_user_id,p_amount,p_status,coalesce(nullif(trim(p_source_type),''),'other'),p_description,p_reference_code,coalesce(p_earned_at,now()),auth.uid())
 returning id into v_id;
 return jsonb_build_object('success',true,'earning_id',v_id);
end $$;

revoke all on function public.student_earnings_summary() from public;
revoke all on function public.admin_add_student_earning(uuid,numeric,text,text,text,timestamptz,text) from public;
grant execute on function public.student_earnings_summary() to authenticated;
grant execute on function public.admin_add_student_earning(uuid,numeric,text,text,text,timestamptz,text) to authenticated;
