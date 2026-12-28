-- AMORA membership foundation; run manually in Supabase SQL Editor.
-- No existing member/profile records are changed.
begin;
create table if not exists public.amora_memberships (
 user_id uuid primary key references auth.users(id) on delete cascade,
 plan text not null default 'free' check (plan in ('free','gold','platinum')),
 status text not null default 'inactive' check (status in ('inactive','active','past_due','canceled','expired')),
 current_period_end timestamptz,
 updated_at timestamptz not null default now()
);
alter table public.amora_memberships enable row level security;
revoke all on table public.amora_memberships from public, anon, authenticated;
grant select on table public.amora_memberships to authenticated;
drop policy if exists amora_membership_read_own on public.amora_memberships;
create policy amora_membership_read_own on public.amora_memberships for select to authenticated using ((select auth.uid())=user_id);
commit;
-- No client insert/update/delete policies. Future verified payment workflow only.
-- Payments, renewal, cancellation and entitlement enforcement are not implemented here.
