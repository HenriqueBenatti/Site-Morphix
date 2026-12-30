-- MORPHIX 0003: clientes, pedidos, vendas, receitas e despesas + visões financeiras.
-- Definições (sem contar nada duas vezes):
--   Faturamento bruto = soma dos itens das VENDAS (regime de competência, por data da venda).
--   Receita líquida   = vendas líquidas (bruto - desconto - taxas) + OUTRAS receitas (tabela revenues, nunca vendas).
--   Lucro bruto       = vendas líquidas - custo dos produtos vendidos (snapshot gravado em cada item).
--   Despesas operacionais = despesas exceto 'materials' (já entram no custo do produto) e 'equipment' (investimento).
--   Lucro líquido     = lucro bruto + outras receitas - despesas operacionais.
--   Fluxo de caixa    = entradas efetivamente recebidas - saídas efetivamente pagas (inclui materiais e equipamentos).

create type public.payment_status as enum ('pending','paid','cancelled');
create type public.expense_category as enum ('materials','maintenance','energy','equipment','packaging','fees','other');
create type public.order_status as enum ('quote','queued','printing','ready','delivered','cancelled');

create table public.customers (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  name text not null check (length(trim(name)) > 0), phone text, email text, notes text,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique (id, workspace_id)
);
create unique index customers_name_uq on public.customers(workspace_id, lower(name));
create trigger customers_updated before update on public.customers for each row execute function public.set_updated_at();

create table public.sales (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  customer_id uuid,
  sold_on date not null default current_date,
  payment_status public.payment_status not null default 'pending',
  paid_on date,
  gross_amount numeric(12,2) not null default 0 check (gross_amount >= 0),     -- mantido pelo trigger a partir dos itens
  discount numeric(12,2) not null default 0 check (discount >= 0),
  fees numeric(12,2) not null default 0 check (fees >= 0),
  net_amount numeric(12,2) generated always as (gross_amount - discount - fees) stored,
  notes text, client_request_id uuid,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique (id, workspace_id),
  check ((payment_status = 'paid') = (paid_on is not null)),
  foreign key (customer_id, workspace_id) references public.customers(id, workspace_id) on delete set null (customer_id)
);
create index on public.sales(workspace_id, sold_on desc);
create unique index sales_idem on public.sales(workspace_id, client_request_id) where client_request_id is not null;
create trigger sales_updated before update on public.sales for each row execute function public.set_updated_at();

create table public.orders (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  customer_id uuid, product_id uuid, sale_id uuid,
  description text not null check (length(trim(description)) > 0),
  quantity integer not null default 1 check (quantity > 0),
  total_value numeric(12,2) not null default 0 check (total_value >= 0),
  due_date date, status public.order_status not null default 'queued', notes text,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique (id, workspace_id),
  foreign key (customer_id, workspace_id) references public.customers(id, workspace_id) on delete set null (customer_id),
  foreign key (product_id, workspace_id) references public.products(id, workspace_id) on delete set null (product_id),
  foreign key (sale_id, workspace_id) references public.sales(id, workspace_id) on delete set null (sale_id)
);
create index on public.orders(workspace_id, status, due_date);
create trigger orders_updated before update on public.orders for each row execute function public.set_updated_at();

create table public.sale_items (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  sale_id uuid not null, product_id uuid, print_job_id uuid,
  description text not null check (length(trim(description)) > 0),
  quantity integer not null default 1 check (quantity > 0),
  unit_price numeric(12,2) not null check (unit_price >= 0),
  unit_cost_snapshot numeric(12,2) not null check (unit_cost_snapshot >= 0),   -- custo congelado na venda
  total numeric(12,2) generated always as (quantity * unit_price) stored,
  foreign key (sale_id, workspace_id) references public.sales(id, workspace_id) on delete cascade,
  foreign key (product_id, workspace_id) references public.products(id, workspace_id) on delete set null (product_id),
  foreign key (print_job_id, workspace_id) references public.print_jobs(id, workspace_id) on delete set null (print_job_id)
);
create index on public.sale_items(workspace_id, sale_id);
create index on public.sale_items(workspace_id, product_id);

create function public.sale_item_snapshot() returns trigger language plpgsql as $$
begin
  if new.unit_cost_snapshot is null then
    select manufacturing_cost into new.unit_cost_snapshot from public.products where id = new.product_id and workspace_id = new.workspace_id;
    new.unit_cost_snapshot := coalesce(new.unit_cost_snapshot, 0);
  end if;
  return new;
end $$;
create trigger sale_items_snapshot before insert on public.sale_items for each row execute function public.sale_item_snapshot();

create function public.recalc_sale(sid uuid, wid uuid) returns void language sql as $$
  update public.sales set gross_amount = (select coalesce(sum(total), 0) from public.sale_items where sale_id = sid and workspace_id = wid)
   where id = sid and workspace_id = wid
$$;
create function public.recalc_sale_gross() returns trigger language plpgsql as $$
begin
  if tg_op in ('UPDATE','DELETE') then perform public.recalc_sale(old.sale_id, old.workspace_id); end if;
  if tg_op in ('INSERT','UPDATE') then perform public.recalc_sale(new.sale_id, new.workspace_id); end if;
  return null;
end $$;
create trigger sale_items_gross after insert or update or delete on public.sale_items for each row execute function public.recalc_sale_gross();

-- Receitas que NÃO são vendas (ex.: serviços avulsos). Venda nunca é lançada aqui.
create table public.revenues (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  description text not null check (length(trim(description)) > 0), category text not null default 'other',
  amount numeric(12,2) not null check (amount > 0),
  received_on date not null default current_date,
  printer_id uuid, product_id uuid, print_job_id uuid,
  notes text, client_request_id uuid,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique (id, workspace_id),
  foreign key (printer_id, workspace_id) references public.printers(id, workspace_id) on delete set null (printer_id),
  foreign key (product_id, workspace_id) references public.products(id, workspace_id) on delete set null (product_id),
  foreign key (print_job_id, workspace_id) references public.print_jobs(id, workspace_id) on delete set null (print_job_id)
);
create index on public.revenues(workspace_id, received_on desc);
create unique index revenues_idem on public.revenues(workspace_id, client_request_id) where client_request_id is not null;
create trigger revenues_updated before update on public.revenues for each row execute function public.set_updated_at();

create table public.expenses (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  category public.expense_category not null default 'other',
  description text not null check (length(trim(description)) > 0),
  amount numeric(12,2) not null check (amount > 0),
  incurred_on date not null default current_date,
  paid_on date,                                  -- NULL = ainda não pago (fora do fluxo de caixa)
  supplier text,
  printer_id uuid, product_id uuid, print_job_id uuid, filament_id uuid,
  notes text, client_request_id uuid,
  created_by uuid default auth.uid() references public.profiles(id) on delete set null,
  created_at timestamptz not null default now(), updated_at timestamptz not null default now(),
  unique (id, workspace_id),
  foreign key (printer_id, workspace_id) references public.printers(id, workspace_id) on delete set null (printer_id),
  foreign key (product_id, workspace_id) references public.products(id, workspace_id) on delete set null (product_id),
  foreign key (print_job_id, workspace_id) references public.print_jobs(id, workspace_id) on delete set null (print_job_id),
  foreign key (filament_id, workspace_id) references public.filaments(id, workspace_id) on delete set null (filament_id)
);
create index on public.expenses(workspace_id, incurred_on desc);
create unique index expenses_idem on public.expenses(workspace_id, client_request_id) where client_request_id is not null;
create trigger expenses_updated before update on public.expenses for each row execute function public.set_updated_at();

alter table public.printer_maintenance add column expense_id uuid;
alter table public.printer_maintenance add foreign key (expense_id, workspace_id) references public.expenses(id, workspace_id) on delete set null (expense_id);

-- ===== Indicadores financeiros mensais =====
create view public.v_financial_monthly with (security_invoker = true) as
select workspace_id, month,
  sum(gross) as gross_revenue,
  sum(sales_net) + sum(other_rev) as net_revenue,
  sum(cogs) as cogs,
  sum(sales_net) - sum(cogs) as gross_profit,
  sum(opex) as operating_expenses,
  sum(inv) as investments,
  sum(sales_net) - sum(cogs) + sum(other_rev) - sum(opex) as net_profit,
  sum(cash_in) as cash_in, sum(cash_out) as cash_out, sum(cash_in) - sum(cash_out) as cash_flow
from (
  select s.workspace_id, date_trunc('month', s.sold_on)::date as month, s.gross_amount as gross, s.net_amount as sales_net,
         coalesce((select sum(i.quantity * i.unit_cost_snapshot) from public.sale_items i where i.sale_id = s.id and i.workspace_id = s.workspace_id), 0) as cogs,
         0::numeric as other_rev, 0::numeric as opex, 0::numeric as inv, 0::numeric as cash_in, 0::numeric as cash_out
    from public.sales s where s.payment_status <> 'cancelled'
  union all
  select workspace_id, date_trunc('month', received_on)::date, 0, 0, 0, amount, 0, 0, amount, 0 from public.revenues
  union all
  select workspace_id, date_trunc('month', incurred_on)::date, 0, 0, 0, 0,
         case when category not in ('materials','equipment') then amount else 0 end,
         case when category = 'equipment' then amount else 0 end, 0, 0 from public.expenses
  union all
  select workspace_id, date_trunc('month', paid_on)::date, 0, 0, 0, 0, 0, 0, net_amount, 0 from public.sales where payment_status = 'paid'
  union all
  select workspace_id, date_trunc('month', paid_on)::date, 0, 0, 0, 0, 0, 0, 0, amount from public.expenses where paid_on is not null
) x group by workspace_id, month;

create view public.v_product_performance with (security_invoker = true) as
select p.id as product_id, p.workspace_id, p.name,
       coalesce(sum(i.quantity) filter (where s.payment_status <> 'cancelled'), 0) as units_sold,
       coalesce(sum(i.total) filter (where s.payment_status <> 'cancelled'), 0) as revenue,
       coalesce(sum(i.quantity * i.unit_cost_snapshot) filter (where s.payment_status <> 'cancelled'), 0) as cost,
       coalesce(sum(i.total - i.quantity * i.unit_cost_snapshot) filter (where s.payment_status <> 'cancelled'), 0) as profit
from public.products p
left join public.sale_items i on i.product_id = p.id and i.workspace_id = p.workspace_id
left join public.sales s on s.id = i.sale_id and s.workspace_id = i.workspace_id
group by p.id, p.workspace_id, p.name;
