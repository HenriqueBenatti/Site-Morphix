-- MORPHIX 0001: núcleo multi-tenant (perfis, workspaces, membros, planos, assinaturas, auditoria)
-- Regra de ouro: todo dado de negócio pertence a um workspace e só é visível a seus membros (RLS).

create type public.workspace_role as enum ('owner','admin','member');
create type public.subscription_status as enum ('active','trialing','past_due','canceled');

create function public.set_updated_at() returns trigger language plpgsql as $$
begin new.updated_at = now(); return new; end $$;

-- Planos: os limites ficam no banco e podem ser alterados com UPDATE (sem mexer no frontend).
-- Convenção: -1 = ilimitado. Preço NULL = a definir (nenhum valor foi inventado).
create table public.plans (
  code text primary key check (code ~ '^[a-z0-9_-]+$'),
  name text not null,
  description text,
  price_cents integer check (price_cents is null or price_cents >= 0),
  currency text not null default 'BRL',
  limits jsonb not null default '{}'::jsonb,
  features jsonb not null default '{}'::jsonb,
  is_active boolean not null default true,
  sort_order integer not null default 0,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger plans_updated before update on public.plans for each row execute function public.set_updated_at();

insert into public.plans (code, name, description, limits, features, sort_order) values
('free','MORPHIX Free','Para começar com uma impressora',
 '{"printers":1,"filaments":10,"products":25,"print_jobs_per_month":60,"members":1,"storage_mb":100}',
 '{"advanced_reports":false,"exports":false,"history_days":90}',1),
('pro','MORPHIX Pro','Para operações com várias máquinas',
 '{"printers":10,"filaments":500,"products":1000,"print_jobs_per_month":-1,"members":10,"storage_mb":5000}',
 '{"advanced_reports":true,"exports":true,"history_days":-1}',2);

create table public.profiles (
  id uuid primary key references auth.users(id) on delete cascade,
  full_name text not null default '',
  locale text not null default 'pt-BR' check (locale in ('pt-BR','en')),
  avatar_path text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger profiles_updated before update on public.profiles for each row execute function public.set_updated_at();

create table public.workspaces (
  id uuid primary key default gen_random_uuid(),
  name text not null check (length(trim(name)) between 1 and 80),
  owner_id uuid not null references public.profiles(id),
  currency text not null default 'BRL' check (currency ~ '^[A-Z]{3}$'),
  timezone text not null default 'America/Sao_Paulo',
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger workspaces_updated before update on public.workspaces for each row execute function public.set_updated_at();

create table public.user_settings (
  user_id uuid primary key references public.profiles(id) on delete cascade,
  default_workspace_id uuid references public.workspaces(id) on delete set null,
  preferences jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);
create trigger user_settings_updated before update on public.user_settings for each row execute function public.set_updated_at();

create table public.workspace_members (
  workspace_id uuid not null references public.workspaces(id) on delete cascade,
  user_id uuid not null references public.profiles(id) on delete cascade,
  role public.workspace_role not null default 'member',
  created_at timestamptz not null default now(),
  primary key (workspace_id, user_id)
);
create index workspace_members_user_idx on public.workspace_members(user_id);

create table public.subscriptions (
  id uuid primary key default gen_random_uuid(),
  workspace_id uuid not null unique references public.workspaces(id) on delete cascade,
  plan_code text not null references public.plans(code),
  status public.subscription_status not null default 'active',
  current_period_end timestamptz,
  provider text,                      -- gateway futuro (stripe, mercadopago, ...)
  provider_customer_id text,
  provider_subscription_id text,
  created_at timestamptz not null default now(),
  updated_at timestamptz not null default now()
);
create trigger subscriptions_updated before update on public.subscriptions for each row execute function public.set_updated_at();

-- Auditoria: imutável (sem política de update/delete) e sem FK para sobreviver à exclusão do workspace.
create table public.audit_logs (
  id bigint generated always as identity primary key,
  workspace_id uuid,
  user_id uuid,
  action text not null,
  table_name text not null,
  record_id uuid,
  old_data jsonb,
  new_data jsonb,
  created_at timestamptz not null default now()
);
create index audit_logs_ws_idx on public.audit_logs(workspace_id, created_at desc);

-- ===== Funções de permissão (SECURITY DEFINER evita recursão de RLS) =====
create function public.is_member(ws uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.workspace_members m where m.workspace_id = ws and m.user_id = (select auth.uid()))
$$;
create function public.has_role(ws uuid, roles public.workspace_role[]) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.workspace_members m where m.workspace_id = ws and m.user_id = (select auth.uid()) and m.role = any(roles))
$$;
create function public.is_admin(ws uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select public.has_role(ws, array['owner','admin']::public.workspace_role[])
$$;
create function public.shares_workspace(other uuid) returns boolean language sql stable security definer set search_path = '' as $$
  select exists (select 1 from public.workspace_members a join public.workspace_members b on a.workspace_id = b.workspace_id
                 where a.user_id = (select auth.uid()) and b.user_id = other)
$$;

-- Limites e recursos do plano (lidos do banco; nunca do frontend)
create function public.plan_limit(ws uuid, k text) returns integer language plpgsql stable security definer set search_path = '' as $$
declare v integer; found_active boolean;
begin
  select true, (p.limits ->> k)::integer into found_active, v
    from public.subscriptions s join public.plans p on p.code = s.plan_code
   where s.workspace_id = ws and s.status in ('active','trialing');
  if found_active then return coalesce(v, -1); end if;
  select (limits ->> k)::integer into v from public.plans where code = 'free';
  return coalesce(v, -1);
end $$;
create function public.plan_feature(ws uuid, k text) returns boolean language plpgsql stable security definer set search_path = '' as $$
declare v boolean; found_active boolean;
begin
  select true, (p.features ->> k)::boolean into found_active, v
    from public.subscriptions s join public.plans p on p.code = s.plan_code
   where s.workspace_id = ws and s.status in ('active','trialing');
  if found_active then return coalesce(v, false); end if;
  select (features ->> k)::boolean into v from public.plans where code = 'free';
  return coalesce(v, false);
end $$;

-- ===== Cadastro automático: perfil + workspace + owner + assinatura Free =====
create function public.on_workspace_created() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  insert into public.workspace_members (workspace_id, user_id, role) values (new.id, new.owner_id, 'owner');
  insert into public.subscriptions (workspace_id, plan_code, status) values (new.id, 'free', 'active');
  return new;
end $$;
create trigger workspace_created after insert on public.workspaces for each row execute function public.on_workspace_created();

create function public.handle_new_user() returns trigger language plpgsql security definer set search_path = '' as $$
declare ws uuid; nm text; loc text;
begin
  nm  := coalesce(nullif(new.raw_user_meta_data ->> 'full_name', ''), split_part(coalesce(new.email, ''), '@', 1), '');
  loc := case when new.raw_user_meta_data ->> 'locale' in ('pt-BR','en') then new.raw_user_meta_data ->> 'locale' else 'pt-BR' end;
  insert into public.profiles (id, full_name, locale) values (new.id, nm, loc);
  insert into public.workspaces (name, owner_id) values (case when nm = '' then 'Meu espaço' else nm end, new.id) returning id into ws;
  insert into public.user_settings (user_id, default_workspace_id) values (new.id, ws);
  return new;
end $$;
create trigger on_auth_user_created after insert on auth.users for each row execute function public.handle_new_user();

-- Nunca deixar um workspace sem owner e impedir troca de chave do vínculo
create function public.guard_workspace_members() returns trigger language plpgsql security definer set search_path = '' as $$
begin
  if tg_op = 'UPDATE' and (new.user_id <> old.user_id or new.workspace_id <> old.workspace_id) then
    raise exception 'MEMBER_KEY_IMMUTABLE' using errcode = 'MX006';
  end if;
  if old.role = 'owner' and (tg_op = 'DELETE' or new.role <> 'owner') then
    if exists (select 1 from public.workspaces w where w.id = old.workspace_id)
       and not exists (select 1 from public.workspace_members m where m.workspace_id = old.workspace_id and m.role = 'owner' and m.user_id <> old.user_id) then
      raise exception 'LAST_OWNER' using errcode = 'MX006';
    end if;
  end if;
  return case when tg_op = 'DELETE' then old else new end;
end $$;
create trigger workspace_members_guard before update or delete on public.workspace_members for each row execute function public.guard_workspace_members();

-- ===== RLS =====
alter table public.plans enable row level security;
alter table public.profiles enable row level security;
alter table public.user_settings enable row level security;
alter table public.workspaces enable row level security;
alter table public.workspace_members enable row level security;
alter table public.subscriptions enable row level security;
alter table public.audit_logs enable row level security;

create policy plans_read on public.plans for select to anon, authenticated using (is_active);

create policy profiles_select on public.profiles for select to authenticated
  using (id = (select auth.uid()) or (select public.shares_workspace(id)));
create policy profiles_update on public.profiles for update to authenticated
  using (id = (select auth.uid())) with check (id = (select auth.uid()));

create policy settings_all on public.user_settings for all to authenticated
  using (user_id = (select auth.uid())) with check (user_id = (select auth.uid())
    and (default_workspace_id is null or (select public.is_member(default_workspace_id))));

create policy workspaces_select on public.workspaces for select to authenticated using ((select public.is_member(id)));
create policy workspaces_insert on public.workspaces for insert to authenticated with check (owner_id = (select auth.uid()));
create policy workspaces_update on public.workspaces for update to authenticated
  using ((select public.is_admin(id))) with check ((select public.is_admin(id)));
create policy workspaces_delete on public.workspaces for delete to authenticated
  using ((select public.has_role(id, array['owner']::public.workspace_role[])));

create policy members_select on public.workspace_members for select to authenticated using ((select public.is_member(workspace_id)));
create policy members_insert on public.workspace_members for insert to authenticated
  with check ((select public.has_role(workspace_id, array['owner']::public.workspace_role[]))
           or ((select public.is_admin(workspace_id)) and role <> 'owner'));
create policy members_update on public.workspace_members for update to authenticated
  using ((select public.has_role(workspace_id, array['owner']::public.workspace_role[])) or ((select public.is_admin(workspace_id)) and role <> 'owner'))
  with check ((select public.has_role(workspace_id, array['owner']::public.workspace_role[])) or ((select public.is_admin(workspace_id)) and role <> 'owner'));
create policy members_delete on public.workspace_members for delete to authenticated
  using ((select public.has_role(workspace_id, array['owner']::public.workspace_role[]))
      or ((select public.is_admin(workspace_id)) and role <> 'owner') or user_id = (select auth.uid()));

-- Assinaturas: leitura para membros; escrita somente pelo backend (service_role / webhooks de pagamento)
create policy subscriptions_select on public.subscriptions for select to authenticated using ((select public.is_member(workspace_id)));
create policy audit_select on public.audit_logs for select to authenticated using ((select public.is_admin(workspace_id)));
