-- MORPHIX 0009: criação atômica de impressões (com filamentos) e Realtime dos módulos operacionais.

-- Cria a impressão e seus materiais numa única transação. Repetir a chamada com o mesmo p_request
-- devolve a impressão já criada (proteção contra duplicidade por duplo clique ou queda de conexão).
create function public.create_print_job(
  p_workspace uuid, p_name text, p_printer uuid default null, p_estimated_minutes integer default null,
  p_notes text default null, p_materials jsonb default '[]'::jsonb, p_request uuid default null
) returns public.print_jobs language plpgsql as $$
declare j public.print_jobs; m jsonb;
begin
  if p_request is not null then
    select * into j from public.print_jobs where workspace_id = p_workspace and client_request_id = p_request;
    if found then return j; end if;
  end if;
  insert into public.print_jobs (workspace_id, name, printer_id, estimated_minutes, notes, client_request_id)
  values (p_workspace, p_name, p_printer, p_estimated_minutes, p_notes, p_request) returning * into j;
  for m in select * from jsonb_array_elements(coalesce(p_materials, '[]'::jsonb)) loop
    insert into public.print_job_materials (workspace_id, print_job_id, filament_id, weight_g, is_waste)
    values (p_workspace, j.id, (m ->> 'filament_id')::uuid, (m ->> 'weight_g')::numeric, coalesce((m ->> 'is_waste')::boolean, false));
  end loop;
  return j;
end $$;

do $$ begin
  if exists (select 1 from pg_publication where pubname = 'supabase_realtime') then
    alter publication supabase_realtime add table public.printers, public.filaments, public.filament_movements,
      public.print_jobs, public.print_job_materials, public.printer_maintenance;
  end if;
end $$;
