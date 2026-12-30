-- MORPHIX 0007: privilégios. O anon (visitante sem login) só enxerga os planos; tudo mais exige login + RLS.
revoke all on all tables in schema public from anon;
revoke all on all sequences in schema public from anon;
grant select on public.plans to anon;
grant select, insert, update, delete on all tables in schema public to authenticated;
-- Escritas que só o backend (service_role) pode fazer
revoke insert, update, delete on public.plans from authenticated;
revoke insert, update, delete on public.subscriptions from authenticated;
revoke insert, update, delete on public.audit_logs from authenticated;
revoke update, delete on public.filament_movements from authenticated;
-- Tabelas futuras: nunca expor ao anon por padrão
alter default privileges in schema public revoke all on tables from anon;
