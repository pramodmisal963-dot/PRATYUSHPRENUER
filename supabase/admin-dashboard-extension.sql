-- Pratyush Skillpreneur Admin Dashboard extension
-- Run this AFTER admin-approval-setup.sql in Supabase SQL Editor.

alter table public.student_profiles
  add column if not exists is_restricted boolean not null default false,
  add column if not exists restriction_note text,
  add column if not exists restricted_at timestamptz;

create table if not exists public.admin_site_settings (
  id integer primary key default 1 check (id = 1),
  settings jsonb not null default '{"offers":[],"social":{"instagram":"","facebook":"","youtube":"","linkedin":""},"website":{"announcement":"","hero_title":"","hero_subtitle":""}}'::jsonb,
  updated_at timestamptz not null default now(),
  updated_by uuid references auth.users(id)
);
insert into public.admin_site_settings(id) values (1) on conflict (id) do nothing;
alter table public.admin_site_settings enable row level security;

create or replace function public.admin_dashboard_stats()
returns jsonb language plpgsql security definer set search_path=public,auth as $$
declare v jsonb;
begin
 if not exists(select 1 from public.admin_users where user_id=auth.uid()) then raise exception 'Admin access required'; end if;
 select jsonb_build_object(
  'total',count(*),
  'approved',count(*) filter(where account_status='approved'),
  'pending',count(*) filter(where payment_status='pending'),
  'rejected',count(*) filter(where account_status='rejected'),
  'restricted',count(*) filter(where is_restricted),
  'today',count(*) filter(where created_at::date=current_date),
  'by_package',coalesce((select jsonb_agg(jsonb_build_object('package',p.package_name,'registrations',p.n) order by p.n desc) from (select coalesce(package_name,'Not selected') package_name,count(*) n from public.student_profiles group by package_name) p),'[]'::jsonb)
 ) into v from public.student_profiles;
 return v;
end $$;

create or replace function public.admin_list_students()
returns jsonb language plpgsql security definer set search_path=public,auth as $$
declare v jsonb;
begin
 if not exists(select 1 from public.admin_users where user_id=auth.uid()) then raise exception 'Admin access required'; end if;
 select coalesce(jsonb_agg(to_jsonb(x) order by x.created_at desc),'[]'::jsonb) into v
 from (
  select p.id,p.full_name,p.email,p.mobile,p.city,p.state,p.education,p.interested_course,
         p.package_name,p.package_price,p.payment_status,p.payment_utr,p.account_status,
         p.student_id,p.is_restricted,p.restriction_note,p.created_at,
         u.last_sign_in_at,u.banned_until
  from public.student_profiles p left join auth.users u on u.id=p.id
 ) x;
 return v;
end $$;

create or replace function public.admin_update_student(
 p_user_id uuid,p_full_name text,p_mobile text,p_city text,p_state text,p_education text,p_interested_course text
) returns jsonb language plpgsql security definer set search_path=public,auth as $$
begin
 if not exists(select 1 from public.admin_users where user_id=auth.uid()) then raise exception 'Admin access required'; end if;
 update public.student_profiles set full_name=nullif(trim(p_full_name),''),mobile=nullif(trim(p_mobile),''),city=nullif(trim(p_city),''),state=nullif(trim(p_state),''),education=nullif(trim(p_education),''),interested_course=nullif(trim(p_interested_course),''),updated_at=now() where id=p_user_id;
 if not found then raise exception 'Student record not found'; end if;
 return jsonb_build_object('success',true);
end $$;

create or replace function public.admin_set_student_restriction(p_user_id uuid,p_restrict boolean,p_reason text default null)
returns jsonb language plpgsql security definer set search_path=public,auth as $$
begin
 if not exists(select 1 from public.admin_users where user_id=auth.uid()) then raise exception 'Admin access required'; end if;
 update auth.users set banned_until=case when p_restrict then now()+interval '100 years' else null end where id=p_user_id;
 if not found then raise exception 'Auth user not found'; end if;
 update public.student_profiles set is_restricted=p_restrict,restriction_note=case when p_restrict then nullif(trim(p_reason),'') else null end,restricted_at=case when p_restrict then now() else null end,updated_at=now() where id=p_user_id;
 return jsonb_build_object('success',true,'restricted',p_restrict);
end $$;

create or replace function public.admin_get_site_settings()
returns jsonb language plpgsql security definer set search_path=public,auth as $$
declare v jsonb;
begin
 if not exists(select 1 from public.admin_users where user_id=auth.uid()) then raise exception 'Admin access required'; end if;
 select settings into v from public.admin_site_settings where id=1;
 return coalesce(v,'{}'::jsonb);
end $$;

create or replace function public.admin_save_site_settings(p_settings jsonb)
returns jsonb language plpgsql security definer set search_path=public,auth as $$
begin
 if not exists(select 1 from public.admin_users where user_id=auth.uid()) then raise exception 'Admin access required'; end if;
 if jsonb_typeof(p_settings) <> 'object' then raise exception 'Settings must be a JSON object'; end if;
 insert into public.admin_site_settings(id,settings,updated_at,updated_by) values(1,p_settings,now(),auth.uid())
 on conflict(id) do update set settings=excluded.settings,updated_at=now(),updated_by=auth.uid();
 return jsonb_build_object('success',true);
end $$;

create or replace function public.get_public_site_settings()
returns jsonb language sql security definer set search_path=public as $$
 select coalesce(settings,'{}'::jsonb) from public.admin_site_settings where id=1;
$$;

revoke all on function public.admin_dashboard_stats() from public;
revoke all on function public.admin_list_students() from public;
revoke all on function public.admin_update_student(uuid,text,text,text,text,text,text) from public;
revoke all on function public.admin_set_student_restriction(uuid,boolean,text) from public;
revoke all on function public.admin_get_site_settings() from public;
revoke all on function public.admin_save_site_settings(jsonb) from public;
grant execute on function public.admin_dashboard_stats() to authenticated;
grant execute on function public.admin_list_students() to authenticated;
grant execute on function public.admin_update_student(uuid,text,text,text,text,text,text) to authenticated;
grant execute on function public.admin_set_student_restriction(uuid,boolean,text) to authenticated;
grant execute on function public.admin_get_site_settings() to authenticated;
grant execute on function public.admin_save_site_settings(jsonb) to authenticated;
grant execute on function public.get_public_site_settings() to anon,authenticated;
