-- MORPHIX 0004: Row Level Security das tabelas operacionais e financeiras.
-- Matriz de permissões (configurável por política):
--   Leitura: qualquer membro do workspace.
--   Escrita operacional (filamentos, produção, produtos, clientes, pedidos, vendas): membro, admin e owner.
--   Escrita estrutural/financeira (impressoras, manutenção, receitas, despesas): admin e owner.
--   Exclusão: admin e owner.   Movimentações de estoque: só leitura e inclusão (livro imutável).

do $$
declare t text;
begin
  foreach t in array array['filaments','print_jobs','print_job_materials','products','product_materials','product_pricing_history','customers','orders','sales','sale_items'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy %I on public.%I for select to authenticated using ((select public.is_member(workspace_id)))', t || '_select', t);
    execute format('create policy %I on public.%I for insert to authenticated with check ((select public.is_member(workspace_id)))', t || '_insert', t);
    execute format('create policy %I on public.%I for update to authenticated using ((select public.is_member(workspace_id))) with check ((select public.is_member(workspace_id)))', t || '_update', t);
    execute format('create policy %I on public.%I for delete to authenticated using ((select public.is_admin(workspace_id)))', t || '_delete', t);
  end loop;
  foreach t in array array['printers','printer_maintenance','revenues','expenses'] loop
    execute format('alter table public.%I enable row level security', t);
    execute format('create policy %I on public.%I for select to authenticated using ((select public.is_member(workspace_id)))', t || '_select', t);
    execute format('create policy %I on public.%I for insert to authenticated with check ((select public.is_admin(workspace_id)))', t || '_insert', t);
    execute format('create policy %I on public.%I for update to authenticated using ((select public.is_admin(workspace_id))) with check ((select public.is_admin(workspace_id)))', t || '_update', t);
    execute format('create policy %I on public.%I for delete to authenticated using ((select public.is_admin(workspace_id)))', t || '_delete', t);
  end loop;
end $$;

alter table public.filament_movements enable row level security;
create policy filament_movements_select on public.filament_movements for select to authenticated using ((select public.is_member(workspace_id)));
create policy filament_movements_insert on public.filament_movements for insert to authenticated with check ((select public.is_member(workspace_id)));
