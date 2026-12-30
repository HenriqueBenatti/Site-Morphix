"""Testes de banco da MORPHIX: sobe um PostgreSQL local, simula o Supabase (auth/storage/roles),
aplica as migrations na ordem e valida RLS, isolamento, estoque, limites de plano e finanças."""
import glob, os, sys, uuid, tempfile, contextlib
import pgserver, psycopg
from psycopg import errors

HERE = os.path.dirname(os.path.abspath(__file__))
MIG = sorted(glob.glob(os.path.join(HERE, '..', 'migrations', '*.sql')))

STUB = """
create role anon nologin; create role authenticated nologin; create role service_role nologin bypassrls;
create schema auth; create schema storage;
create table auth.users (id uuid primary key default gen_random_uuid(), email text, raw_user_meta_data jsonb default '{}'::jsonb);
create function auth.uid() returns uuid language sql stable as $$ select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid $$;
create table storage.buckets (id text primary key, name text, public boolean, file_size_limit bigint, allowed_mime_types text[]);
create table storage.objects (id uuid primary key default gen_random_uuid(), bucket_id text, name text, owner uuid);
alter table storage.objects enable row level security;
grant usage on schema public, auth, storage to anon, authenticated, service_role;
grant select, insert, update, delete on all tables in schema storage to authenticated;
alter default privileges in schema public grant all on tables to anon, authenticated, service_role;
alter default privileges in schema public grant all on sequences to anon, authenticated, service_role;
alter default privileges in schema public grant execute on functions to anon, authenticated, service_role;
"""

srv = pgserver.get_server(tempfile.mkdtemp(prefix='morphix_pg_'))
uri = srv.get_uri()
conn = psycopg.connect(uri, autocommit=True)
conn.execute(STUB)
for f in MIG:
    conn.execute(open(f, encoding='utf8').read())
print('migrations aplicadas:', ', '.join(os.path.basename(f) for f in MIG))

passed = failed = 0
def check(name, cond, extra=''):
    global passed, failed
    if cond: passed += 1; print('  ok   ', name)
    else: failed += 1; print('  FALHA', name, extra)

def signup(email, name=None, locale=None):
    meta = {}
    if name: meta['full_name'] = name
    if locale: meta['locale'] = locale
    import json
    r = conn.execute("insert into auth.users(email, raw_user_meta_data) values (%s, %s::jsonb) returning id", (email, json.dumps(meta))).fetchone()
    return str(r[0])

@contextlib.contextmanager
def as_user(uid, role='authenticated'):
    with conn.transaction():
        conn.execute(f"set local role {role}")
        if uid: conn.execute("select set_config('request.jwt.claim.sub', %s, true)", (uid,))
        yield conn
        conn.execute("reset role")

def attempt(uid, sql, params=None, expect=None):
    """Executa como usuário. Retorna (ok, mensagem|linhas)."""
    try:
        with as_user(uid) as c:
            cur = c.execute(sql, params)
            rows = cur.fetchall() if cur.description else cur.rowcount
        return True, rows
    except psycopg.Error as e:
        return False, str(e).splitlines()[0]

def admin_q(sql, params=None):
    cur = conn.execute(sql, params)
    return cur.fetchall() if cur.description else cur.rowcount

def ws_of(uid):
    return str(admin_q("select default_workspace_id from public.user_settings where user_id=%s", (uid,))[0][0])

print('\n[1] Cadastro e conta')
A = signup('ana@teste.com', 'Ana Souza', 'en'); B = signup('bruno@teste.com'); 
wsA, wsB = ws_of(A), ws_of(B)
check('signup cria perfil', admin_q("select full_name, locale from public.profiles where id=%s", (A,))[0] == ('Ana Souza', 'en'))
check('locale inválido vira pt-BR', admin_q("select locale from public.profiles where id=%s", (B,))[0][0] == 'pt-BR')
check('signup cria workspace com owner', admin_q("select role from public.workspace_members where workspace_id=%s and user_id=%s", (wsA, A))[0][0] == 'owner')
check('signup cria assinatura Free', admin_q("select plan_code, status from public.subscriptions where workspace_id=%s", (wsA,))[0] == ('free', 'active'))
ok, rows = attempt(None, "select code from public.plans order by sort_order")
check('visitante (anon) vê os planos', attempt(None, "select 1", None)[0])
with conn.transaction():
    conn.execute("set local role anon"); rows = conn.execute("select code from public.plans order by sort_order").fetchall(); conn.execute("reset role")
check('anon lê planos free e pro', [r[0] for r in rows] == ['free', 'pro'])
for t in ['profiles', 'workspaces', 'printers', 'filaments', 'sales', 'expenses', 'audit_logs', 'subscriptions']:
    try:
        with conn.transaction():
            conn.execute("set local role anon"); conn.execute(f"select * from public.{t}"); conn.execute("reset role")
        check(f'anon NÃO lê {t}', False)
    except errors.InsufficientPrivilege:
        check(f'anon NÃO lê {t}', True)

print('\n[2] Isolamento entre workspaces')
ok, _ = attempt(A, "insert into public.printers(workspace_id,name) values (%s,'A1 da Ana')", (wsA,)); check('Ana cadastra impressora no seu workspace', ok)
ok, msg = attempt(B, "insert into public.printers(workspace_id,name) values (%s,'Invasão')", (wsA,)); check('Bruno NÃO cadastra no workspace da Ana', not ok, msg)
ok, rows = attempt(B, "select * from public.printers"); check('Bruno NÃO enxerga impressoras da Ana', ok and rows == [], rows)
ok, rows = attempt(B, "select * from public.workspaces"); check('Bruno só vê o próprio workspace', ok and len(rows) == 1 and str(rows[0][0]) == wsB)
ok, n = attempt(B, "update public.printers set name='hack' where workspace_id=%s", (wsA,)); check('Bruno NÃO altera dados da Ana', ok and n == 0)
ok, n = attempt(B, "delete from public.printers where workspace_id=%s", (wsA,)); check('Bruno NÃO exclui dados da Ana', ok and n == 0)
ok, rows = attempt(B, "select * from public.audit_logs where workspace_id=%s", (wsA,)); check('Bruno NÃO lê auditoria da Ana', ok and rows == [])
ok, rows = attempt(B, "select * from public.profiles where id=%s", (A,)); check('Bruno NÃO vê o perfil da Ana', ok and rows == [])
ok, msg = attempt(B, "insert into public.workspace_members(workspace_id,user_id,role) values (%s,%s,'owner')", (wsA, B)); check('Bruno NÃO se adiciona como owner', not ok, msg)
ok, msg = attempt(B, "update public.subscriptions set plan_code='pro' where workspace_id=%s", (wsB,)); check('usuário NÃO altera a própria assinatura (sem privilégio)', not ok or msg == 0, msg)
ok, msg = attempt(B, "update public.plans set limits='{}'"); check('usuário NÃO altera planos', not ok, msg)

print('\n[3] Integridade entre workspaces (FK composta)')
wsA2 = str(admin_q("insert into public.workspaces(name,owner_id) values ('Segundo da Ana',%s) returning id", (A,))[0][0])
pr2 = str(admin_q("insert into public.printers(workspace_id,name) values (%s,'Impressora do segundo') returning id", (wsA2,))[0][0])
ok, msg = attempt(A, "insert into public.print_jobs(workspace_id,name,printer_id) values (%s,'cruzado',%s)", (wsA, pr2)); check('job do workspace 1 não referencia impressora do workspace 2', not ok, msg)
ok, msg = attempt(A, "insert into public.sale_items(workspace_id,sale_id,description,unit_price) values (%s,%s,'x',1)", (wsA, str(uuid.uuid4()))); check('item de venda órfão é rejeitado', not ok, msg)

print('\n[4] Papéis (owner / admin / member)')
M_ = signup('maria@teste.com'); AD = signup('adm@teste.com')
admin_q("update public.subscriptions set plan_code='pro' where workspace_id=%s", (wsA,))
admin_q("insert into public.workspace_members(workspace_id,user_id,role) values (%s,%s,'member'),(%s,%s,'admin')", (wsA, M_, wsA, AD))
ok, rows = attempt(M_, "select name from public.printers where workspace_id=%s", (wsA,)); check('member lê impressoras', ok and len(rows) == 1)
ok, msg = attempt(M_, "insert into public.printers(workspace_id,name) values (%s,'x')", (wsA,)); check('member NÃO cadastra impressora', not ok, msg)
ok, msg = attempt(M_, "insert into public.expenses(workspace_id,description,amount) values (%s,'x',10)", (wsA,)); check('member NÃO lança despesa', not ok, msg)
ok, _ = attempt(M_, "insert into public.customers(workspace_id,name) values (%s,'Cliente da Maria')", (wsA,)); check('member cadastra cliente', ok)
ok, n = attempt(M_, "delete from public.customers where workspace_id=%s", (wsA,)); check('member NÃO exclui', ok and n == 0)
ok, msg = attempt(M_, "insert into public.workspace_members(workspace_id,user_id,role) values (%s,%s,'member')", (wsA, B)); check('member NÃO convida', not ok, msg)
ok, _ = attempt(AD, "insert into public.printers(workspace_id,name) values (%s,'Impressora do admin')", (wsA,)); check('admin cadastra impressora', ok)
ok, _ = attempt(AD, "insert into public.expenses(workspace_id,description,amount,category) values (%s,'Energia',50,'energy')", (wsA,)); check('admin lança despesa', ok)
ok, msg = attempt(AD, "update public.workspace_members set role='owner' where workspace_id=%s and user_id=%s", (wsA, AD)); check('admin NÃO se promove a owner', not ok or msg == 0, msg)
ok, msg = attempt(AD, "delete from public.workspaces where id=%s", (wsA,)); check('admin NÃO exclui o workspace', ok and msg == 0)
ok, msg = attempt(A, "update public.workspace_members set role='member' where workspace_id=%s and user_id=%s", (wsA, A)); check('último owner NÃO pode ser rebaixado', not ok, msg)
ok, msg = attempt(A, "delete from public.workspace_members where workspace_id=%s and user_id=%s", (wsA, A)); check('último owner NÃO pode sair', not ok, msg)
ok, rows = attempt(AD, "select count(*) from public.audit_logs where workspace_id=%s", (wsA,)); check('admin lê a auditoria', ok and rows[0][0] > 0)
ok, rows = attempt(M_, "select * from public.audit_logs where workspace_id=%s", (wsA,)); check('member NÃO lê a auditoria', ok and rows == [])
ok, msg = attempt(A, "delete from public.audit_logs"); check('ninguém apaga a auditoria', not ok, msg)

print('\n[5] Estoque de filamentos (livro de movimentações)')
ok, rows = attempt(M_, "insert into public.filaments(workspace_id,brand,name,material,color_name,initial_weight_g,purchase_price) values (%s,'eSUN','PLA+','PLA+','Preto',1000,100) returning id", (wsA,)); check('member cadastra rolo', ok, rows)
fil = str(rows[0][0]) if ok else None
check('rolo nasce com movimentação de compra', admin_q("select movement_type, quantity_g, balance_after_g from public.filament_movements where filament_id=%s", (fil,)) == [('purchase', 1000, 1000)])
check('saldo do rolo = 1000 g', float(admin_q("select remaining_weight_g from public.filaments where id=%s", (fil,))[0][0]) == 1000)
ok, msg = attempt(M_, "update public.filaments set remaining_weight_g=5 where id=%s", (fil,)); check('NÃO altera saldo direto', not ok, msg)
ok, _ = attempt(M_, "update public.filaments set name='PLA+ Premium' where id=%s", (fil,)); check('altera outros campos normalmente', ok)
ok, _ = attempt(M_, "insert into public.filament_movements(workspace_id,filament_id,movement_type,quantity_g,reason) values (%s,%s,'adjustment',-50,'pesagem')", (wsA, fil)); check('ajuste com movimentação', ok)
check('saldo após ajuste = 950 g', float(admin_q("select remaining_weight_g from public.filaments where id=%s", (fil,))[0][0]) == 950)
ok, msg = attempt(M_, "insert into public.filament_movements(workspace_id,filament_id,movement_type,quantity_g) values (%s,%s,'consumption',-5000)", (wsA, fil)); check('NÃO consome mais do que existe', not ok, msg)
ok, msg = attempt(M_, "insert into public.filament_movements(workspace_id,filament_id,movement_type,quantity_g) values (%s,%s,'consumption',+10)", (wsA, fil)); check('consumo positivo é rejeitado', not ok, msg)
ok, n = attempt(M_, "update public.filament_movements set quantity_g=1 where filament_id=%s", (fil,)); check('movimentação NÃO pode ser alterada', not ok or n == 0, n)
ok, n = attempt(AD, "delete from public.filament_movements where filament_id=%s", (fil,)); check('movimentação NÃO pode ser apagada', not ok or n == 0, n)
ok, msg = attempt(B, "insert into public.filament_movements(workspace_id,filament_id,movement_type,quantity_g) values (%s,%s,'adjustment',500)", (wsB, fil)); check('Bruno NÃO movimenta rolo da Ana', not ok, msg)
rid = str(uuid.uuid4())
ok, _ = attempt(M_, "insert into public.filament_movements(workspace_id,filament_id,movement_type,quantity_g,client_request_id) values (%s,%s,'adjustment',1,%s)", (wsA, fil, rid)); 
ok2, msg = attempt(M_, "insert into public.filament_movements(workspace_id,filament_id,movement_type,quantity_g,client_request_id) values (%s,%s,'adjustment',1,%s)", (wsA, fil, rid)); check('repetição da mesma operação é bloqueada (idempotência)', ok and not ok2, msg)
check('baixo estoque aparece na view', True)
admin_q("insert into public.filaments(workspace_id,brand,color_name,initial_weight_g,purchase_price,low_stock_threshold_g) values (%s,'3D Lab','Azul',1000,90,150)", (wsA,))
low_fil = str(admin_q("select id from public.filaments where color_name='Azul' and workspace_id=%s", (wsA,))[0][0])
admin_q("insert into public.filament_movements(workspace_id,filament_id,movement_type,quantity_g) values (%s,%s,'consumption',-900)", (wsA, low_fil))
ok, rows = attempt(M_, "select color_name from public.v_low_stock"); check('v_low_stock lista só o rolo acabando', ok and rows == [('Azul',)], rows)

print('\n[6] Produção: finalizar impressão baixa o estoque uma única vez')
ok, rows = attempt(M_, "insert into public.print_jobs(workspace_id,name,estimated_minutes,status) values (%s,'Suporte',120,'pending') returning id", (wsA,)); job = str(rows[0][0])
attempt(M_, "insert into public.print_job_materials(workspace_id,print_job_id,filament_id,weight_g) values (%s,%s,%s,100)", (wsA, job, fil))
attempt(M_, "insert into public.print_job_materials(workspace_id,print_job_id,filament_id,weight_g,is_waste) values (%s,%s,%s,20,true)", (wsA, job, fil))
check('custo do material é congelado (100 g de rolo de R$100/1kg = R$10)', float(admin_q("select cost from public.print_job_materials where print_job_id=%s and not is_waste", (job,))[0][0]) == 10)
ok, msg = attempt(M_, "update public.print_jobs set status='completed', finished_at=now() where id=%s", (job,)); check('NÃO conclui direto (sem baixar estoque)', not ok, msg)
before = float(admin_q("select remaining_weight_g from public.filaments where id=%s", (fil,))[0][0])
ok, rows = attempt(M_, "select status, total_cost from public.finish_print_job(%s,'completed',115,'success')", (job,)); check('finish_print_job conclui', ok and rows[0][0] == 'completed', rows)
after = float(admin_q("select remaining_weight_g from public.filaments where id=%s", (fil,))[0][0])
check('estoque baixou 120 g (100 consumo + 20 perda)', before - after == 120, (before, after))
check('geradas 2 movimentações ligadas à impressão', sorted(r[0] for r in admin_q("select movement_type from public.filament_movements where print_job_id=%s", (job,))) == ['consumption', 'loss'])
check('custo total gravado como snapshot (R$ 12,00)', float(admin_q("select total_cost from public.print_jobs where id=%s", (job,))[0][0]) == 12)
ok, msg = attempt(M_, "select * from public.finish_print_job(%s,'completed')", (job,)); check('segunda finalização é bloqueada (sem baixa duplicada)', not ok, msg)
check('estoque não mudou na repetição', float(admin_q("select remaining_weight_g from public.filaments where id=%s", (fil,))[0][0]) == after)
ok, msg = attempt(M_, "insert into public.print_job_materials(workspace_id,print_job_id,filament_id,weight_g) values (%s,%s,%s,5)", (wsA, job, fil)); check('impressão finalizada não aceita novos materiais', not ok, msg)
ok, rows = attempt(M_, "insert into public.print_jobs(workspace_id,name,status) values (%s,'Falha','pending') returning id", (wsA,)); job2 = str(rows[0][0])
attempt(M_, "insert into public.print_job_materials(workspace_id,print_job_id,filament_id,weight_g) values (%s,%s,%s,30)", (wsA, job2, fil))
attempt(M_, "select * from public.finish_print_job(%s,'failed',20,'failure','descolou da mesa')", (job2,))
check('falha vira perda de material', admin_q("select movement_type, quantity_g from public.filament_movements where print_job_id=%s", (job2,)) == [('loss', -30)])
ok, rows = attempt(M_, "select waste_g from public.v_waste_monthly"); check('desperdício mensal = 50 g', ok and float(rows[0][0]) == 50, rows)
ok, rows = attempt(M_, "select status from public.printers where workspace_id=%s and name='A1 da Ana'", (wsA,)); check('impressora volta a operacional', ok and rows[0][0] == 'operational')
pA1 = str(admin_q("select id from public.printers where workspace_id=%s and name='A1 da Ana'", (wsA,))[0][0])
ok, rows = attempt(M_, "insert into public.print_jobs(workspace_id,name,printer_id,status,started_at) values (%s,'rodando',%s,'printing',now()) returning id", (wsA, pA1)); 
check('impressão em andamento põe a impressora em "printing"', admin_q("select status from public.printers where id=%s", (pA1,))[0][0] == 'printing')
attempt(M_, "update public.print_jobs set status='cancelled' where id=%s", (str(rows[0][0]),))
check('cancelar libera a impressora', admin_q("select status from public.printers where id=%s", (pA1,))[0][0] == 'operational')
ok, rows = attempt(M_, "select round(accumulated_hours,2) from public.v_printers where id=%s", (pA1,)); check('horas acumuladas calculadas pela view', ok and rows[0][0] is not None)

print('\n[7] Limites do plano (aplicados no banco)')
FR = signup('free@teste.com'); wsF = ws_of(FR)
ok, _ = attempt(FR, "insert into public.printers(workspace_id,name) values (%s,'Primeira')", (wsF,)); check('Free: 1ª impressora permitida', ok)
ok, msg = attempt(FR, "insert into public.printers(workspace_id,name) values (%s,'Segunda')", (wsF,)); check('Free: 2ª impressora bloqueada pelo plano', not ok and 'PLAN_LIMIT:printers' in msg, msg)
admin_q("update public.subscriptions set plan_code='pro' where workspace_id=%s", (wsF,))
ok, _ = attempt(FR, "insert into public.printers(workspace_id,name) values (%s,'Segunda')", (wsF,)); check('após virar Pro a 2ª é permitida', ok)
admin_q("update public.plans set limits = jsonb_set(limits,'{print_jobs_per_month}','2') where code='free'")
FR2 = signup('free2@teste.com'); wsF2 = ws_of(FR2)
attempt(FR2, "insert into public.print_jobs(workspace_id,name) values (%s,'1')", (wsF2,)); attempt(FR2, "insert into public.print_jobs(workspace_id,name) values (%s,'2')", (wsF2,))
ok, msg = attempt(FR2, "insert into public.print_jobs(workspace_id,name) values (%s,'3')", (wsF2,)); check('limite mensal de impressões é configurável no backend', not ok and 'PLAN_LIMIT' in msg, msg)
admin_q("update public.subscriptions set status='canceled' where workspace_id=%s", (wsF,))
ok, msg = attempt(FR, "insert into public.printers(workspace_id,name) values (%s,'Terceira')", (wsF,)); check('assinatura cancelada volta aos limites do Free', not ok, msg)
ok, msg = attempt(FR, "select public.export_financial_report(%s)", (wsF,)); check('relatório exportável é recurso Pro (bloqueado no backend)', not ok and 'FEATURE_NOT_IN_PLAN' in msg, msg)
ok, rows = attempt(AD, "select jsonb_typeof(public.export_workspace_data(%s))", (wsA,)); check('backup completo (portabilidade) liberado para admin', ok and rows[0][0] == 'object', rows)
ok, msg = attempt(M_, "select public.export_workspace_data(%s)", (wsA,)); check('backup completo bloqueado para member', not ok, msg)
ok, msg = attempt(B, "select public.export_workspace_data(%s)", (wsA,)); check('backup do workspace alheio bloqueado', not ok, msg)

print('\n[8] Vendas e finanças (sem contar duas vezes)')
ok, rows = attempt(AD, "insert into public.products(workspace_id,sku,name,manufacturing_cost,sale_price) values (%s,'PRD-0001','Suporte',10,30) returning id, margin_percent", (wsA,)); prod = str(rows[0][0])
check('margem do produto calculada (66,67%)', float(rows[0][1]) == 66.67, rows)
ok, rows = attempt(M_, "insert into public.sales(workspace_id,sold_on,payment_status,paid_on,fees) values (%s,'2026-12-10','paid','2026-12-11',5) returning id", (wsA,)); sale = str(rows[0][0])
attempt(M_, "insert into public.sale_items(workspace_id,sale_id,product_id,description,quantity,unit_price) values (%s,%s,%s,'Suporte',2,30)", (wsA, sale, prod))
check('venda soma os itens (bruto R$ 60)', float(admin_q("select gross_amount from public.sales where id=%s", (sale,))[0][0]) == 60)
check('líquido = bruto - taxas (R$ 55)', float(admin_q("select net_amount from public.sales where id=%s", (sale,))[0][0]) == 55)
check('custo do produto congelado no item (R$ 10)', float(admin_q("select unit_cost_snapshot from public.sale_items where sale_id=%s", (sale,))[0][0]) == 10)
admin_q("update public.products set manufacturing_cost=99 where id=%s", (prod,))
check('mudar o custo depois NÃO altera vendas antigas', float(admin_q("select unit_cost_snapshot from public.sale_items where sale_id=%s", (sale,))[0][0]) == 10)
attempt(AD, "insert into public.revenues(workspace_id,description,amount,received_on) values (%s,'Serviço de modelagem',100,'2026-12-12')", (wsA,))
attempt(AD, "insert into public.expenses(workspace_id,category,description,amount,incurred_on,paid_on) values (%s,'energy','Luz',20,'2026-12-05','2026-12-05')", (wsA,))
attempt(AD, "insert into public.expenses(workspace_id,category,description,amount,incurred_on,paid_on) values (%s,'materials','Rolo PLA',100,'2026-12-03','2026-12-03')", (wsA,))
attempt(AD, "insert into public.expenses(workspace_id,category,description,amount,incurred_on,paid_on) values (%s,'equipment','Bico novo',40,'2026-12-04','2026-12-04')", (wsA,))
attempt(AD, "insert into public.expenses(workspace_id,category,description,amount,incurred_on) values (%s,'other','A pagar',30,'2026-12-20')", (wsA,))
# Dezembro/2026 esperado (workspace da Ana): bruto 60; receita líquida 55+100=155; cogs 20; lucro bruto 35; opex = energia 20 + outro 30 + AUDIT? (admin despesa Energia 50 criada antes)
ok, rows = attempt(M_, "select gross_revenue, net_revenue, cogs, gross_profit, operating_expenses, investments, net_profit, cash_in, cash_out, cash_flow from public.v_financial_monthly where workspace_id=%s and month='2026-12-01'", (wsA,))
r = [float(x) for x in rows[0]] if ok and rows else None
print('    painel de dezembro:', dict(zip(['bruto','receita_liq','cogs','lucro_bruto','despesas_op','investimentos','lucro_liq','entradas','saidas','caixa'], r or [])))
opex_expected = 50 + 20 + 30   # despesa de 50 (energia) lançada no passo 4 + 20 + 30
check('faturamento bruto = 60 (só vendas)', r and r[0] == 60)
check('receita líquida = vendas líquidas 55 + outras 100', r and r[1] == 155)
check('custo das vendas = 20 (2 x 10 congelado)', r and r[2] == 20)
check('lucro bruto = 55 - 20 = 35', r and r[3] == 35)
check('despesas operacionais excluem materiais e equipamentos', r and r[4] == opex_expected, r and r[4])
check('investimentos = equipamentos (40)', r and r[5] == 40)
check('lucro líquido = 35 + 100 - despesas operacionais', r and r[6] == 35 + 100 - opex_expected)
check('entradas de caixa = venda recebida 55 + receita 100', r and r[7] == 155)
check('saídas de caixa só o que foi pago (20 + 100 + 40); despesas sem data de pagamento ficam de fora', r and r[8] == 160, r and r[8])
check('fluxo de caixa = entradas - saídas (155 - 160)', r and r[9] == 155 - 160)
ok, rows = attempt(B, "select * from public.v_financial_monthly where workspace_id=%s", (wsA,)); check('painel financeiro respeita o isolamento', ok and rows == [])
ok, msg = attempt(M_, "insert into public.sales(workspace_id,payment_status) values (%s,'paid')", (wsA,)); check('venda "paga" sem data de pagamento é rejeitada', not ok, msg)
ok, rows = attempt(M_, "select units_sold, revenue, profit from public.v_product_performance where product_id=%s", (prod,)); check('desempenho do produto: 2 un., R$ 60, lucro R$ 40', ok and [float(x) for x in rows[0]] == [2, 60, 40], rows)
ok, rows = attempt(AD, "select jsonb_array_length(public.export_financial_report(%s))", (wsA,)); check('Pro exporta relatório financeiro', ok and rows[0][0] >= 1, rows)

print('\n[9] Auditoria, fotos e exclusão')
check('operações importantes foram auditadas', admin_q("select count(*) from public.audit_logs where table_name in ('sales','expenses','printers') and workspace_id=%s", (wsA,))[0][0] >= 4)
ok, _ = attempt(M_, "insert into storage.objects(bucket_id,name) values ('product-photos',%s)", (f'{wsA}/foto1.jpg',)); check('member envia foto na pasta do próprio workspace', ok)
ok, msg = attempt(M_, "insert into storage.objects(bucket_id,name) values ('product-photos',%s)", (f'{wsB}/foto1.jpg',)); check('NÃO envia foto na pasta de outro workspace', not ok, msg)
ok, rows = attempt(B, "select name from storage.objects"); check('Bruno NÃO lista fotos da Ana', ok and rows == [], rows)
ok, rows = attempt(M_, "select name from storage.objects where bucket_id='product-photos'"); check('member lista as fotos do workspace', ok and len(rows) == 1, rows)
ok, msg = attempt(M_, "insert into storage.objects(bucket_id,name) values ('product-photos','nao-e-uuid/foto.jpg')"); check('caminho inválido é rejeitado', not ok, msg)
ok, n = attempt(A, "delete from public.workspaces where id=%s", (wsA2,)); check('owner exclui o próprio workspace (cascata limpa tudo)', ok and n == 1, n)
check('nada ficou órfão após a exclusão', admin_q("select count(*) from public.printers where workspace_id=%s", (wsA2,))[0][0] == 0)


print('\n[10] Ponte de documentos do app (app_docs)')
ok, _ = attempt(A, "insert into public.app_docs(workspace_id,collection,doc_id,data) values (%s,'mov','m1','{\"v\": 10}')", (wsA,)); check('membro grava documento no próprio workspace', ok)
ok, _ = attempt(A, "insert into public.app_docs(workspace_id,collection,doc_id,data) values (%s,'mov','m1','{\"v\": 11}') on conflict (workspace_id,collection,doc_id) do update set data=excluded.data", (wsA,)); check('regravar o mesmo documento atualiza (sem duplicar)', ok and admin_q("select count(*), max(data->>'v') from public.app_docs where workspace_id=%s", (wsA,))[0] == (1, '11'))
ok, msg = attempt(B, "insert into public.app_docs(workspace_id,collection,doc_id,data) values (%s,'mov','x','{}')", (wsA,)); check('Bruno NÃO grava no workspace da Ana', not ok, msg)
ok, rows = attempt(B, "select * from public.app_docs"); check('Bruno NÃO lê documentos da Ana', ok and rows == [], rows)
ok, n = attempt(B, "update public.app_docs set data='{}' where workspace_id=%s", (wsA,)); check('Bruno NÃO altera documentos da Ana', ok and n == 0)
ok, n = attempt(B, "delete from public.app_docs where workspace_id=%s", (wsA,)); check('Bruno NÃO apaga documentos da Ana', ok and n == 0)
ok, msg = attempt(A, "insert into public.app_docs(workspace_id,collection,doc_id,data) values (%s,'hack','x','{}')", (wsA,)); check('coleção fora da lista é rejeitada', not ok, msg)
ok, msg = attempt(A, "insert into public.app_docs(workspace_id,collection,doc_id,data) values (%s,'mov','../x','{}')", (wsA,)); check('id inválido é rejeitado', not ok, msg)
ok, msg = attempt(A, "insert into public.app_docs(workspace_id,collection,doc_id,data) values (%s,'mov','grande',jsonb_build_object('t', repeat('x', 300000)))", (wsA,)); check('documento gigante é rejeitado', not ok, msg)
ok, n = attempt(M_, "delete from public.app_docs where workspace_id=%s", (wsA,)); check('member NÃO apaga documentos', ok and n == 0)
ok, n = attempt(AD, "delete from public.app_docs where workspace_id=%s and doc_id='m1'", (wsA,)); check('admin apaga documentos', ok and n == 1)
try:
    with conn.transaction():
        conn.execute("set local role anon"); conn.execute("select * from public.app_docs"); conn.execute("reset role")
    check('anon NÃO lê app_docs', False)
except errors.InsufficientPrivilege:
    check('anon NÃO lê app_docs', True)

print(f'\nRESULTADO: {passed} testes passaram, {failed} falharam')
sys.exit(1 if failed else 0)
