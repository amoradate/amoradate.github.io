-- AMORA notification outbox. Apply only after reviewing and testing on staging.
create schema if not exists amora_private;
revoke all on schema amora_private from public, anon, authenticated;
create table if not exists amora_private.email_jobs (
 id bigint generated always as identity primary key,
 event_key text not null unique, recipient uuid not null references auth.users(id) on delete cascade,
 kind text not null check(kind in ('welcome','login','like','match','message')),
 created_at timestamptz not null default now(), available_at timestamptz not null default now(),
 locked_until timestamptz, attempts int not null default 0, sent_at timestamptz, last_error text
);
create index if not exists email_jobs_pending on amora_private.email_jobs(available_at) where sent_at is null;
create table if not exists amora_private.email_preferences (
 user_id uuid primary key references auth.users(id) on delete cascade,
 likes boolean not null default true, matches boolean not null default true, messages boolean not null default true
);
create or replace function public.amora_email_preferences()
returns table(likes boolean,matches boolean,messages boolean) language sql security definer set search_path='' as $$
 select coalesce(p.likes,true),coalesce(p.matches,true),coalesce(p.messages,true)
 from (select auth.uid() id) u left join amora_private.email_preferences p on p.user_id=u.id where u.id is not null;
$$;
create or replace function public.amora_set_email_preferences(p_likes boolean,p_matches boolean,p_messages boolean)
returns void language plpgsql security definer set search_path='' as $$
begin
 if auth.uid() is null or p_likes is null or p_matches is null or p_messages is null then raise exception 'Invalid preferences'; end if;
 insert into amora_private.email_preferences values(auth.uid(),p_likes,p_matches,p_messages)
 on conflict(user_id) do update set likes=excluded.likes,matches=excluded.matches,messages=excluded.messages;
end $$;
revoke all on function public.amora_email_preferences(), public.amora_set_email_preferences(boolean,boolean,boolean) from public,anon;
grant execute on function public.amora_email_preferences(), public.amora_set_email_preferences(boolean,boolean,boolean) to authenticated;
create or replace function amora_private.enqueue(p_key text,p_recipient uuid,p_kind text)
returns void language plpgsql security definer set search_path='' as $$
begin
 insert into amora_private.email_jobs(event_key,recipient,kind)
 select p_key,p_recipient,p_kind where exists(select 1 from auth.users u where u.id=p_recipient and u.email_confirmed_at is not null and u.email is not null)
 and (p_kind not in ('like','match','message') or coalesce((select case p_kind when 'like' then likes when 'match' then matches when 'message' then messages end from amora_private.email_preferences where user_id=p_recipient),true))
 on conflict(event_key) do nothing;
end $$;
create or replace function amora_private.welcome_trigger() returns trigger language plpgsql security definer set search_path='' as $$
begin
 if new.email_confirmed_at is not null and (tg_op='INSERT' or old.email_confirmed_at is null) then perform amora_private.enqueue('welcome:'||new.id,new.id,'welcome'); end if;
 return new;
end $$;
drop trigger if exists amora_welcome_email on auth.users;
create trigger amora_welcome_email after insert or update of email_confirmed_at on auth.users for each row execute function amora_private.welcome_trigger();
create or replace function amora_private.match_trigger() returns trigger language plpgsql security definer set search_path='' as $$
begin
 perform amora_private.enqueue('match:'||new.id||':'||new.user_one,new.user_one,'match');
 perform amora_private.enqueue('match:'||new.id||':'||new.user_two,new.user_two,'match');
 return new;
end $$;
drop trigger if exists amora_match_email on public.matches;
create trigger amora_match_email after insert on public.matches for each row execute function amora_private.match_trigger();
create or replace function amora_private.message_trigger() returns trigger language plpgsql security definer set search_path='' as $$
declare target uuid;
begin
 select case when m.user_one=new.sender_id then m.user_two when m.user_two=new.sender_id then m.user_one end into target from public.matches m where m.id=new.match_id;
 if target is not null then perform amora_private.enqueue('message:'||new.id,target,'message'); end if;
 return new;
end $$;
drop trigger if exists amora_message_email on public.messages;
create trigger amora_message_email after insert on public.messages for each row execute function amora_private.message_trigger();
-- Call after an explicit successful password login; session ID is deduplicated.
create or replace function public.amora_login_notice() returns void language plpgsql security definer set search_path='' as $$
declare uid uuid:=auth.uid(); sid text:=auth.jwt()->>'session_id';
begin
 if uid is null or sid is null then raise exception 'No authenticated session'; end if;
 if exists(select 1 from amora_private.email_jobs where recipient=uid and kind='login' and created_at>now()-interval '15 minutes') then return; end if;
 perform amora_private.enqueue('login:'||sid,uid,'login');
end $$;
revoke all on function public.amora_login_notice() from public,anon;
grant execute on function public.amora_login_notice() to authenticated;
-- Service-role only worker RPCs. Claim atomically, lease for retry after crash.
create or replace function public.amora_claim_email_jobs() returns table(job_id bigint, recipient uuid, kind text, attempts int) language sql security definer set search_path='' as $$
 with picked as (select j.id from amora_private.email_jobs j where j.sent_at is null and j.attempts<8 and j.available_at<=now() and (j.locked_until is null or j.locked_until<now()) order by j.id for update skip locked limit 20),
 updated as (update amora_private.email_jobs j set locked_until=now()+interval '5 minutes',attempts=j.attempts+1 from picked p where j.id=p.id returning j.id,j.recipient,j.kind,j.attempts)
 select * from updated;
$$;
create or replace function public.amora_finish_email_job(p_id bigint,p_attempt int,p_sent boolean,p_error text default null) returns void language sql security definer set search_path='' as $$
 update amora_private.email_jobs set sent_at=case when p_sent then now() else sent_at end,locked_until=null,available_at=case when p_sent then available_at else now()+interval '10 minutes' end,last_error=case when p_sent then null else left(p_error,300) end where id=p_id and attempts=p_attempt and sent_at is null;
$$;
revoke all on function public.amora_claim_email_jobs(),public.amora_finish_email_job(bigint,int,boolean,text) from public,anon,authenticated;
grant execute on function public.amora_claim_email_jobs(),public.amora_finish_email_job(bigint,int,boolean,text) to service_role;
-- Existing confirmed users are deliberately not backfilled. Existing data is untouched.
