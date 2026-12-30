-- MORPHIX 0005: limites de plano (no banco), auditoria e RPCs de exportação.

create function public.enforce_plan_limit() returns trigger language plpgsql security definer set search_path = '' as $$
declare lim integer; cnt bigint; k text := tg_argv[0];
begin
  lim := public.plan_limit(new.workspace_id, k);
  if lim < 0 then return new; end if;
  if k = 'print_jobs_per_month' then
    select count(*) into cnt from public.print_jobs where workspace_id = new.workspace_id and created_at >= date_trunc('month', now());
  elsif k = 'members' then
    select count(*) into cnt from public.workspace_members where workspace_id = new.workspace_id;
  else
    execute format('select count(*) from public.%I where workspace_id = $1', tg_table_name) into cnt using new.workspace_id;
  end if;
  if cnt >= lim then
    raise exception 'PLAN_LIMIT:%', k using errcode = 'MX001', detail = format('limit=%s', lim);
  end if;
  return new;
end $$;
create trigger printers_limit before insert on public.printers for each row execute function public.enforce_plan_limit('printers');
create trigger filaments_limit before insert on public.filaments for each row execute function public.enforce_plan_limit('filaments');
create trigger products_limit before insert on public.products for each row execute function public.enforce_plan_limit('products');
create trigger print_jobs_limit before insert on public.print_jobs for each row execute function public.enforce_plan_limit('print_jobs_per_month');
create trigger members_limit before insert on public.workspace_members for each row execute function public.enforce_plan_limit('members');

create function public.assert_feature(ws uuid, k text) returns void language plpgsql stable security definer set search_path = '' as $$
begin
  if not public.plan_feature(ws, k) then raise exception 'FEATURE_NOT_IN_PLAN:%', k using errcode = 'MX007'; end if;
end $$;

-- Auditoria de operações importantes (grava quem, quando, o quê, antes e depois)
create function public.audit_trigger() returns trigger language plpgsql security definer set search_path = '' as $$
declare j jsonb; ws uuid;
begin
  j := to_jsonb(case when tg_op = 'DELETE' then old else new end);
  ws := coalesce((j ->> 'workspace_id')::uuid, case when tg_table_name = 'workspaces' then (j ->> 'id')::uuid end);
  insert into public.audit_logs (workspace_id, user_id, action, table_name, record_id, old_data, new_data)
  values (ws, auth.uid(), tg_op, tg_table_name, (j ->> 'id')::uuid,
          case when tg_op in ('UPDATE','DELETE') then to_jsonb(old) end,
          case when tg_op in ('INSERT','UPDATE') then to_jsonb(new) end);
  return null;
end $$;
do $$
declare t text;
begin
  foreach t in array array['workspaces','workspace_members','subscriptions','printers','printer_maintenance','filaments','products','print_jobs','sales','revenues','expenses'] loop
    execute format('create trigger %I after insert or update or delete on public.%I for each row execute function public.audit_trigger()', t || '_audit', t);
  end loop;
end $$;

-- Relatório financeiro: recurso do plano Pro, verificado no backend
create function public.export_financial_report(p_workspace uuid, p_from date default null, p_to date default null)
returns jsonb language plpgsql stable as $$
begin
  if not public.is_member(p_workspace) then raise exception 'FORBIDDEN' using errcode = 'MX008'; end if;
  perform public.assert_feature(p_workspace, 'exports');
  return coalesce((select jsonb_agg(to_jsonb(v) order by v.month) from public.v_financial_monthly v
                    where v.workspace_id = p_workspace and (p_from is null or v.month >= date_trunc('month', p_from)) and (p_to is null or v.month <= p_to)), '[]'::jsonb);
end $$;

-- Cópia completa dos dados do workspace (portabilidade): disponível a admin/owner em qualquer plano
create function public.export_workspace_data(p_workspace uuid) returns jsonb language plpgsql stable as $$
declare t text; r jsonb := '{}'::jsonb; part jsonb;
begin
  if not public.is_admin(p_workspace) then raise exception 'FORBIDDEN' using errcode = 'MX008'; end if;
  foreach t in array array['printers','printer_maintenance','filaments','filament_movements','products','product_materials','product_pricing_history',
                           'print_jobs','print_job_materials','customers','orders','sales','sale_items','revenues','expenses'] loop
    execute format('select coalesce(jsonb_agg(to_jsonb(x)), ''[]''::jsonb) from public.%I x where workspace_id = $1', t) into part using p_workspace;
    r := r || jsonb_build_object(t, part);
  end loop;
  return jsonb_build_object('app', 'morphix', 'version', 1, 'exported_at', now(), 'workspace_id', p_workspace, 'data', r);
end $$;
