create table if not exists public.skill_chat_usage (
 user_id uuid primary key references auth.users(id) on delete cascade,
 window_start timestamptz not null default now(),
 requests integer not null default 0
);
alter table public.skill_chat_usage enable row level security;
create or replace function public.skill_chat_allow_request()
returns boolean language plpgsql security definer set search_path=public as $$
declare uid uuid:=auth.uid(); allowed boolean;
begin
 if uid is null then return false; end if;
 insert into public.skill_chat_usage as u(user_id,window_start,requests)
 values(uid,now(),1)
 on conflict(user_id) do update set
 window_start=case when u.window_start<=now()-interval '1 minute' then now() else u.window_start end,
 requests=case when u.window_start<=now()-interval '1 minute' then 1 else u.requests+1 end
 where u.window_start<=now()-interval '1 minute' or u.requests<5
 returning true into allowed;
 return coalesce(allowed,false);
end; $$;
revoke all on function public.skill_chat_allow_request() from public,anon;
grant execute on function public.skill_chat_allow_request() to authenticated;