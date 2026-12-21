-- MORPHIX 0002: impressoras, manutenção, filamentos (com livro de movimentações), produtos e produção.
-- Padrão: FKs compostas (id, workspace_id) impedem referência cruzada entre workspaces.

create type public.printer_status as enum ('operational','printing','maintenance','inactive');
create type public.movement_type as enum ('purchase','consumption','adjustment','loss','inventory_correction');
create type public.job_status as enum ('pending','printing','completed','failed','cancelled');
create type public.product_status as enum ('draft','ready','active','paused','archived');

create table public.printers (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  name text not null check (length(trim(name)) between 1 and 80),
  manufacturer text, model text, serial_number text,
  technology text not null default 'FDM' check (technology in ('FDM','SLA','DLP','SLS','OTHER')),
  build_x_mm numeric(8,2) check (build_x_mm is null or build_x_mm > 0),
  build_y_mm numeric(8,2) check (build_y_mm is null or build_y_mm > 0),
  build_z_mm numeric(8,2) check (build_z_mm is null or build_z_mm > 0),
  nozzle_diameter_mm numeric(4,2) check (nozzle_diameter_mm is null or nozzle_diameter_mm > 0),
  acquired_on date,
  purchase_price numeric(12,2) check (purchase_price is null or purchase_price >= 0),
  status public.printer_status not null default 'operational',
  initial_hours numeric(10,2) not null default 0 check (initial_hours >= 0),  -- horas já acumuladas antes do cadastro
  power_watts integer check (power_watts is null or power_watts > 0),
  notes text, photo_path text,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique (id, workspace_id), unique (workspace_id, name)
);
create trigger printers_updated before update on public.printers for each row execute function public.set_updated_at();

create table public.printer_maintenance (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  printer_id uuid not null,
  performed_on date not null default current_date,
  maintenance_type text not null check (length(trim(maintenance_type)) > 0),
  description text,
  cost numeric(12,2) not null default 0 check (cost >= 0),
  operating_hours numeric(10,2) check (operating_hours is null or operating_hours >= 0),
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  unique (id, workspace_id),
  foreign key (printer_id, workspace_id) references public.printers(id, workspace_id) on delete cascade
);
create index on public.printer_maintenance(workspace_id, printer_id, performed_on desc);

create table public.filaments (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  brand text not null default '', name text not null default '',
  material text not null default 'PLA' check (material in ('PLA','PLA+','PETG','ABS','ASA','TPU','PA','PC','OTHER')),
  color_name text not null default '', color_hex text check (color_hex is null or color_hex ~ '^#[0-9A-Fa-f]{6}$'),
  initial_weight_g numeric(10,2) not null check (initial_weight_g > 0),
  remaining_weight_g numeric(10,2) not null default 0 check (remaining_weight_g >= 0),  -- só muda por movimentação
  purchase_price numeric(12,2) not null default 0 check (purchase_price >= 0),
  diameter_mm numeric(4,2) not null default 1.75 check (diameter_mm > 0),
  acquired_on date,
  compatible_printer_id uuid,
  low_stock_threshold_g numeric(10,2) not null default 150 check (low_stock_threshold_g >= 0),
  archived boolean not null default false,
  notes text,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique (id, workspace_id),
  foreign key (compatible_printer_id, workspace_id) references public.printers(id, workspace_id) on delete set null (compatible_printer_id)
);
create index on public.filaments(workspace_id, material);
create trigger filaments_updated before update on public.filaments for each row execute function public.set_updated_at();

-- ===== Produtos =====
create table public.products (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  sku text, name text not null check (length(trim(name)) > 0),
  description text, category text,
  photo_paths text[] not null default '{}', main_photo_index integer not null default 0 check (main_photo_index >= 0),
  estimated_weight_g numeric(10,2) check (estimated_weight_g is null or estimated_weight_g >= 0),
  print_minutes integer check (print_minutes is null or print_minutes >= 0),
  manufacturing_cost numeric(12,2) not null default 0 check (manufacturing_cost >= 0),
  sale_price numeric(12,2) not null default 0 check (sale_price >= 0),
  margin_percent numeric(7,2) generated always as (case when sale_price > 0 then round((sale_price - manufacturing_cost) / sale_price * 100, 2) end) stored,
  status public.product_status not null default 'draft',
  cost_snapshot jsonb not null default '{}'::jsonb,   -- última precificação (calculadora)
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique (id, workspace_id)
);
create unique index products_sku_uq on public.products(workspace_id, sku) where sku is not null;
create trigger products_updated before update on public.products for each row execute function public.set_updated_at();

create table public.product_materials (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  product_id uuid not null, filament_id uuid,
  material text check (material is null or material in ('PLA','PLA+','PETG','ABS','ASA','TPU','PA','PC','OTHER')),
  weight_g numeric(10,2) not null check (weight_g > 0),
  foreign key (product_id, workspace_id) references public.products(id, workspace_id) on delete cascade,
  foreign key (filament_id, workspace_id) references public.filaments(id, workspace_id) on delete set null (filament_id)
);
create index on public.product_materials(workspace_id, product_id);

create table public.product_pricing_history (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  product_id uuid not null,
  snapshot jsonb not null,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  foreign key (product_id, workspace_id) references public.products(id, workspace_id) on delete cascade
);
create index on public.product_pricing_history(workspace_id, product_id, created_at desc);

-- ===== Produção =====
create table public.print_jobs (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  name text not null check (length(trim(name)) > 0),
  product_id uuid, printer_id uuid,
  started_at timestamptz, finished_at timestamptz,
  estimated_minutes integer check (estimated_minutes is null or estimated_minutes >= 0),
  actual_minutes integer check (actual_minutes is null or actual_minutes >= 0),
  status public.job_status not null default 'pending',
  outcome text check (outcome is null or outcome in ('success','partial','failure')),
  failure_reason text,
  total_cost numeric(12,2) check (total_cost is null or total_cost >= 0),   -- snapshot do custo no momento da conclusão
  cost_snapshot jsonb not null default '{}'::jsonb,
  notes text, client_request_id uuid,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique (id, workspace_id),
  foreign key (product_id, workspace_id) references public.products(id, workspace_id) on delete set null (product_id),
  foreign key (printer_id, workspace_id) references public.printers(id, workspace_id) on delete set null (printer_id),
  check (finished_at is null or started_at is null or finished_at >= started_at),
  check (status not in ('completed','failed') or finished_at is not null)
);
create index on public.print_jobs(workspace_id, status, created_at desc);
create index on public.print_jobs(workspace_id, printer_id);
create unique index print_jobs_idem on public.print_jobs(workspace_id, client_request_id) where client_request_id is not null;
create trigger print_jobs_updated before update on public.print_jobs for each row execute function public.set_updated_at();

create table public.print_job_materials (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  print_job_id uuid not null, filament_id uuid not null,
  weight_g numeric(10,2) not null check (weight_g > 0),
  cost numeric(12,2) check (cost is null or cost >= 0),   -- snapshot: peso x preço/g do rolo na hora do cadastro
  is_waste boolean not null default false,
  unique (print_job_id, filament_id, is_waste),
  foreign key (print_job_id, workspace_id) references public.print_jobs(id, workspace_id) on delete cascade,
  foreign key (filament_id, workspace_id) references public.filaments(id, workspace_id) on delete restrict
);
create index on public.print_job_materials(workspace_id, filament_id);

-- ===== Livro de estoque (imutável) =====
create table public.filament_movements (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  filament_id uuid not null,
  movement_type public.movement_type not null,
  quantity_g numeric(10,2) not null check (quantity_g <> 0),          -- com sinal: compra +, consumo/perda -
  balance_after_g numeric(10,2) not null default 0,
  unit_cost_per_kg numeric(12,2) check (unit_cost_per_kg is null or unit_cost_per_kg >= 0),
  reason text, print_job_id uuid,
  occurred_at timestamptz not null default now(),
  client_request_id uuid,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(),
  foreign key (filament_id, workspace_id) references public.filaments(id, workspace_id) on delete cascade,
  foreign key (print_job_id, workspace_id) references public.print_jobs(id, workspace_id) on delete set null (print_job_id),
  check ((movement_type = 'purchase' and quantity_g > 0)
      or (movement_type in ('consumption','loss') and quantity_g < 0)
      or movement_type in ('adjustment','inventory_correction'))
);
create index on public.filament_movements(workspace_id, filament_id, occurred_at desc);
create unique index movements_idem on public.filament_movements(workspace_id, client_request_id) where client_request_id is not null;
create unique index movements_job_once on public.filament_movements(print_job_id, filament_id, movement_type) where print_job_id is not null;

-- O saldo do rolo só muda por movimentação
create function public.guard_filament_stock() returns trigger language plpgsql as $$
begin
  if tg_op = 'INSERT' then new.remaining_weight_g := 0; return new; end if;
  if new.remaining_weight_g is distinct from old.remaining_weight_g and coalesce(current_setting('morphix.stock_write', true), '') <> '1' then
    raise exception 'STOCK_DIRECT_WRITE: altere o estoque por filament_movements' using errcode = 'MX002';
  end if;
  return new;
end $$;
create trigger filaments_guard before insert or update on public.filaments for each row execute function public.guard_filament_stock();

create function public.apply_filament_movement() returns trigger language plpgsql as $$
declare f public.filaments%rowtype; nb numeric;
begin
  select * into f from public.filaments where id = new.filament_id and workspace_id = new.workspace_id for update;
  if not found then raise exception 'FILAMENT_NOT_FOUND' using errcode = 'MX003'; end if;
  nb := f.remaining_weight_g + new.quantity_g;
  if nb < 0 then raise exception 'STOCK_INSUFFICIENT: saldo % g, movimento % g', f.remaining_weight_g, new.quantity_g using errcode = 'MX003'; end if;
  new.balance_after_g := nb;
  perform set_config('morphix.stock_write', '1', true);
  update public.filaments set remaining_weight_g = nb where id = f.id;
  perform set_config('morphix.stock_write', '0', true);
  return new;
end $$;
create trigger filament_movements_apply before insert on public.filament_movements for each row execute function public.apply_filament_movement();

-- Todo rolo novo nasce com sua movimentação de compra
create function public.filament_initial_purchase() returns trigger language plpgsql as $$
begin
  insert into public.filament_movements (workspace_id, filament_id, movement_type, quantity_g, unit_cost_per_kg, reason, occurred_at)
  values (new.workspace_id, new.id, 'purchase', new.initial_weight_g, round(new.purchase_price / new.initial_weight_g * 1000, 2), 'Cadastro do rolo', coalesce(new.acquired_on::timestamptz, now()));
  return null;
end $$;
create trigger filaments_initial_purchase after insert on public.filaments for each row execute function public.filament_initial_purchase();

-- Materiais de uma impressão: custo congelado e bloqueio após finalizar
create function public.job_material_guard() returns trigger language plpgsql as $$
declare st public.job_status; f public.filaments%rowtype;
begin
  select status into st from public.print_jobs where id = coalesce(new.print_job_id, old.print_job_id) and workspace_id = coalesce(new.workspace_id, old.workspace_id);
  if found and st in ('completed','failed','cancelled') then raise exception 'JOB_LOCKED' using errcode = 'MX005'; end if;
  if tg_op <> 'DELETE' and new.cost is null then
    select * into f from public.filaments where id = new.filament_id and workspace_id = new.workspace_id;
    if found then new.cost := round(new.weight_g / f.initial_weight_g * f.purchase_price, 2); end if;
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;
create trigger job_materials_guard before insert or update or delete on public.print_job_materials for each row execute function public.job_material_guard();

-- Concluir/falhar só pelo RPC (que gera as movimentações de estoque)
create function public.print_job_status_guard() returns trigger language plpgsql as $$
begin
  if tg_op = 'UPDATE' and new.status in ('completed','failed') and old.status is distinct from new.status
     and coalesce(current_setting('morphix.finish_job', true), '') <> '1'
     and exists (select 1 from public.print_job_materials m where m.print_job_id = new.id) then
    raise exception 'USE_FINISH_PRINT_JOB: finalize pelo RPC finish_print_job' using errcode = 'MX004';
  end if;
  if tg_op = 'UPDATE' and old.status in ('completed','failed','cancelled') and new.status is distinct from old.status then
    raise exception 'JOB_ALREADY_FINISHED' using errcode = 'MX005';
  end if;
  return new;
end $$;
create trigger print_jobs_status_guard before update on public.print_jobs for each row execute function public.print_job_status_guard();

create function public.sync_printer_status() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if new.printer_id is null then return null; end if;
  if new.status = 'printing' then
    update public.printers set status = 'printing' where id = new.printer_id and workspace_id = new.workspace_id and status = 'operational';
  else
    update public.printers p set status = 'operational'
     where p.id = new.printer_id and p.workspace_id = new.workspace_id and p.status = 'printing'
       and not exists (select 1 from public.print_jobs j where j.printer_id = p.id and j.status = 'printing');
  end if;
  return null;
end $$;
create trigger print_jobs_printer_sync after insert or update of status, printer_id on public.print_jobs for each row execute function public.sync_printer_status();

-- RPC atômico: finaliza a impressão, baixa o estoque e congela o custo (protegido contra repetição)
create function public.finish_print_job(
  p_job uuid, p_status public.job_status, p_actual_minutes integer default null, p_outcome text default null,
  p_failure_reason text default null, p_total_cost numeric default null, p_cost_snapshot jsonb default null
) returns public.print_jobs language plpgsql as $$
declare j public.print_jobs; m record;
begin
  if p_status not in ('completed','failed') then raise exception 'INVALID_STATUS' using errcode = 'MX004'; end if;
  select * into j from public.print_jobs where id = p_job for update;
  if not found then raise exception 'JOB_NOT_FOUND' using errcode = 'MX005'; end if;
  if j.status in ('completed','failed','cancelled') then raise exception 'JOB_ALREADY_FINISHED' using errcode = 'MX005'; end if;
  for m in
    select filament_id,
           case when p_status = 'completed' and not is_waste then 'consumption'::public.movement_type else 'loss'::public.movement_type end as mt,
           sum(weight_g) as g
      from public.print_job_materials where print_job_id = p_job group by 1, 2
  loop
    insert into public.filament_movements (workspace_id, filament_id, movement_type, quantity_g, print_job_id, reason)
    values (j.workspace_id, m.filament_id, m.mt, -m.g, p_job, case when m.mt = 'loss' then 'Perda na impressão: ' || j.name else 'Consumo: ' || j.name end);
  end loop;
  perform set_config('morphix.finish_job', '1', true);
  update public.print_jobs set status = p_status, finished_at = coalesce(finished_at, now()),
         actual_minutes = coalesce(p_actual_minutes, actual_minutes),
         outcome = coalesce(p_outcome, case when p_status = 'completed' then 'success' else 'failure' end),
         failure_reason = coalesce(p_failure_reason, failure_reason),
         total_cost = coalesce(p_total_cost, (select sum(cost) from public.print_job_materials where print_job_id = p_job), total_cost),
         cost_snapshot = coalesce(p_cost_snapshot, cost_snapshot)
   where id = p_job returning * into j;
  perform set_config('morphix.finish_job', '0', true);
  return j;
end $$;

-- ===== Views do dashboard (respeitam a RLS de quem consulta) =====
create view public.v_printers with (security_invoker = true) as
select p.*, p.initial_hours + coalesce((select sum(j.actual_minutes) from public.print_jobs j
        where j.printer_id = p.id and j.status in ('completed','failed')), 0) / 60.0 as accumulated_hours
from public.printers p;

create view public.v_low_stock with (security_invoker = true) as
select f.* from public.filaments f
where not f.archived and (f.remaining_weight_g <= f.low_stock_threshold_g or f.remaining_weight_g <= f.initial_weight_g * 0.2);

create view public.v_printer_performance with (security_invoker = true) as
select p.id as printer_id, p.workspace_id, p.name,
       count(j.id) filter (where j.status = 'completed') as jobs_completed,
       count(j.id) filter (where j.status = 'failed') as jobs_failed,
       coalesce(sum(j.actual_minutes) filter (where j.status in ('completed','failed')), 0) / 60.0 as hours,
       coalesce(sum(j.total_cost) filter (where j.status in ('completed','failed')), 0) as total_cost
from public.printers p left join public.print_jobs j on j.printer_id = p.id and j.workspace_id = p.workspace_id
group by p.id, p.workspace_id, p.name;

create view public.v_waste_monthly with (security_invoker = true) as
select workspace_id, date_trunc('month', occurred_at)::date as month, sum(-quantity_g) as waste_g
from public.filament_movements where movement_type = 'loss' group by 1, 2;
