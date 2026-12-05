-- Default ACLs in the production public schema grant service_role extra
-- table privileges. Keep this state table private and limited to sync needs.
begin;

alter table public.compra_agil_sync_recent_state enable row level security;
revoke all privileges on table public.compra_agil_sync_recent_state
  from public, anon, authenticated, service_role;
grant select, insert, update on table public.compra_agil_sync_recent_state
  to service_role;

commit;
