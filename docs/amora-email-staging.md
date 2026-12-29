# AMORA email staging (not production-ready)
Do not merge or deploy until reviewed and tested in a separate Supabase staging project.
1. Verify your sender domain in Resend. Configure Supabase Auth with the native Resend SMTP integration or custom SMTP for confirmation/reset emails. Keep existing auth configuration until tested.
2. Apply the migration to staging after confirming public.matches and public.messages schemas. The migration adds only private outbox/preferences tables, triggers and RPCs. No existing member rows are deleted or backfilled.
3. Deploy amora-email-worker with --no-verify-jwt. Set Edge Function secrets RESEND_API_KEY, AMORA_WORKER_SECRET (strong random value), AMORA_FROM_EMAIL (verified sender), AMORA_SITE_URL (trusted fixed AMORA URL). Never commit keys.
4. Store the same worker secret and project URL in Supabase Vault as amora_worker_secret and project_url. Enable pg_cron and pg_net. Schedule a minute-level worker call from a trusted database role, e.g.:
select cron.schedule('amora-email-worker','* * * * *', $$
 select net.http_post(url := (select decrypted_secret from vault.decrypted_secrets where name='project_url') || '/functions/v1/amora-email-worker', headers := jsonb_build_object('Content-Type','application/json','x-amora-worker-secret',(select decrypted_secret from vault.decrypted_secrets where name='amora_worker_secret')),body := '{}'::jsonb);
$$);
5. Test confirmed new user, explicit password login, match, message, opt-out, retries and unauthorized worker calls. Test delivery to your own address first.
6. Likes are NOT implemented: the actual amora_likes column names must be verified before adding a trigger. Premium payment notices require verified server-side payment events. Login alerts cover explicit password login only, not all auth events.
7. This implementation has bounded retries (8 attempts), generic notification content, no message digest, no bounce suppression webhook and no member-facing preference for security emails. Add monitoring and review Resend idempotency retention and duplicate risk before production. Review rate limits, privacy, email preferences and anti-abuse controls.
8. Only after staging passes, review the GitHub diff and merge/deploy with rollback plan. GitHub Pages remains unchanged on main until merge.
