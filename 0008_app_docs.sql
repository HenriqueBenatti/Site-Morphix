-- MORPHIX 0008: ponte de migração. Guarda os documentos do app atual (financeiro, catálogo, estoque, pedidos, clientes)
-- na nuvem, por workspace, enquanto os módulos migram para as tabelas relacionais das migrations 0002 e 0003.
-- Mesmo isolamento das demais tabelas: só membros do workspace leem e escrevem.
create table public.app_docs (
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  collection text not null check (collection in ('mov','prod','rolo','uso','ped','cli','_')),
  doc_id text not null check (doc_id ~ '^[A-Za-z0-9_-]{1,64}$'),
  data jsonb not null check (jsonb_typeof(data) = 'object' and octet_length(data::text) <= 262144),
  updated_by uuid default auth.uid() references public.profiles(id) on delete set null,
  updated_at timestamptz not null default now(),
  primary key (workspace_id, collection, doc_id)
);
create trigger app_docs_updated before update on public.app_docs for each row execute function public.set_updated_at();

alter table public.app_docs enable row level security;
create policy app_docs_select on public.app_docs for select to authenticated using ((select public.is_member(workspace_id)));
create policy app_docs_insert on public.app_docs for insert to authenticated with check ((select public.is_member(workspace_id)));
create policy app_docs_update on public.app_docs for update to authenticated
  using ((select public.is_member(workspace_id))) with check ((select public.is_member(workspace_id)));
create policy app_docs_delete on public.app_docs for delete to authenticated using ((select public.is_admin(workspace_id)));

revoke all on public.app_docs from anon;
grant select, insert, update, delete on public.app_docs to authenticated;

-- Atualização em tempo real entre aparelhos (só se o Realtime do Supabase existir)
do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    alter publication supabase_realtime add table public.app_docs;
  end if;
end $$;
