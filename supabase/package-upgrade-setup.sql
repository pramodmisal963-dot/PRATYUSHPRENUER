-- Manual package upgrades. Run once in Supabase SQL Editor.
create table if not exists public.package_upgrade_requests(
 id uuid primary key default gen_random_uuid(), student_id uuid not null references public.student_profiles(id),
 from_package text not null, to_package text not null, amount numeric(10,2) not null check(amount>0),
 utr text not null, status text not null default 'pending' check(status in ('pending','approved','rejected')),
 note text, created_at timestamptz not null default now(), reviewed_at timestamptz
);
create unique index if not exists one_pending_upgrade_per_student on public.package_upgrade_requests(student_id) where status='pending';
create unique index if not exists unique_upgrade_utr on public.package_upgrade_requests(upper(utr));
alter table public.package_upgrade_requests enable row level security;
drop policy if exists upgrade_own_read on public.package_upgrade_requests;
create policy upgrade_own_read on public.package_upgrade_requests for select to authenticated using(student_id=auth.uid() or exists(select 1 from public.admin_users where user_id=auth.uid()));
create or replace function public.student_submit_upgrade(p_target text,p_utr text) returns jsonb language plpgsql security definer set search_path=public,auth as $$
declare p public.student_profiles%rowtype; old_price numeric; new_price numeric; u text:=upper(trim(p_utr));
begin
 if auth.uid() is null then raise exception 'Sign in required'; end if;
 select * into p from public.student_profiles where id=auth.uid() for update;
 if not found or p.account_status<>'approved' or p.is_restricted then raise exception 'Approved student account required'; end if;
 old_price:=case p.package_name when 'Starter Package' then 1999 when 'Professional Package' then 3999 when 'Premium Package' then 5999 end;
 new_price:=case p_target when 'Professional Package' then 3999 when 'Premium Package' then 5999 end;
 if old_price is null or new_price is null or new_price<=old_price then raise exception 'Invalid upgrade'; end if;
 if u is null or u !~ '^[A-Z0-9-]{8,40}$' then raise exception 'Invalid UTR'; end if;
 if exists(select 1 from public.student_profiles where upper(payment_utr)=u) then raise exception 'UTR already used'; end if;
 insert into public.package_upgrade_requests(student_id,from_package,to_package,amount,utr) values(p.id,p.package_name,p_target,new_price,u);
 return jsonb_build_object('success',true,'amount',new_price);
end $$;
create or replace function public.admin_list_upgrades() returns table(id uuid,student_name text,from_package text,to_package text,amount numeric,utr text,created_at timestamptz) language plpgsql security definer set search_path=public,auth as $$
begin
 if not exists(select 1 from public.admin_users where user_id=auth.uid()) then raise exception 'Admin only'; end if;
 return query select u.id,coalesce(p.full_name,p.email),u.from_package,u.to_package,u.amount,u.utr,u.created_at from public.package_upgrade_requests u join public.student_profiles p on p.id=u.student_id where u.status='pending' order by u.created_at;
end $$;
create or replace function public.admin_review_upgrade(p_id uuid,p_approve boolean,p_note text default null) returns void language plpgsql security definer set search_path=public,auth as $$
declare u public.package_upgrade_requests%rowtype; p public.student_profiles%rowtype; target_price numeric;
begin
 if not exists(select 1 from public.admin_users where user_id=auth.uid()) then raise exception 'Admin only'; end if;
 select * into u from public.package_upgrade_requests where id=p_id for update;
 if not found or u.status<>'pending' then raise exception 'Request already reviewed or missing'; end if;
 select * into p from public.student_profiles where id=u.student_id for update;
 if p.package_name is distinct from u.from_package then raise exception 'Student package changed; review manually'; end if;
 if not p_approve and coalesce(trim(p_note),'')='' then raise exception 'Rejection reason required'; end if;
 if p_approve then
 target_price:=case u.to_package when 'Professional Package' then 3999 when 'Premium Package' then 5999 end;
 if u.amount is distinct from target_price then raise exception 'Incorrect upgrade amount; verify payment and reject or handle manually'; end if;
 perform set_config('app.package_upgrade','on',true);
 update public.student_profiles set package_name=u.to_package,package_price=target_price,updated_at=now() where id=u.student_id;
 end if;
 update public.package_upgrade_requests set status=case when p_approve then 'approved' else 'rejected' end,note=p_note,reviewed_at=now() where id=p_id;
end $$;
-- Prevent direct package edits by students; existing registration RPC uses its own flag.
create or replace function public.guard_student_package() returns trigger language plpgsql security definer set search_path=public,auth as $$
begin
 if (new.package_name is distinct from old.package_name or new.package_price is distinct from old.package_price)
 and auth.uid()=old.id and not exists(select 1 from public.admin_users where user_id=auth.uid())
 and coalesce(current_setting('app.student_payment_submission',true),'')<>'on'
 and coalesce(current_setting('app.package_upgrade',true),'')<>'on' then raise exception 'Package changes require verified payment'; end if;
 return new;
end $$;
drop trigger if exists guard_student_package on public.student_profiles;
create trigger guard_student_package before update on public.student_profiles for each row execute function public.guard_student_package();
revoke all on function public.student_submit_upgrade(text,text),public.admin_list_upgrades(),public.admin_review_upgrade(uuid,boolean,text) from public;
grant execute on function public.student_submit_upgrade(text,text),public.admin_list_upgrades(),public.admin_review_upgrade(uuid,boolean,text) to authenticated;
