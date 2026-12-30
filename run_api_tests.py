"""Testes de ponta a ponta: PostgreSQL real + PostgREST (a mesma API do Supabase) + supabase-js real + o código do app.
Pré-requisitos: pip install pgserver "psycopg[binary]"; npm i @supabase/supabase-js; binário do PostgREST (v12.x) em POSTGREST_BIN.
Uso: POSTGREST_BIN=/caminho/postgrest NODE_PATH=/caminho/node_modules python run_api_tests.py [caminho/index.html]"""
import glob, json, os, secrets, subprocess, sys, tempfile, time, urllib.request
import pgserver, psycopg

HERE = os.path.dirname(os.path.abspath(__file__))
INDEX = sys.argv[1] if len(sys.argv) > 1 else os.path.join(HERE, '..', '..', 'index.html')
PGRST = os.environ.get('POSTGREST_BIN', 'postgrest')
SECRET = secrets.token_urlsafe(48)

STUB = open(os.path.join(HERE, 'run_tests.py'), encoding='utf8').read().split('STUB = """')[1].split('"""')[0]
# auth.uid() como no Supabase real: lê as claims do JWT
STUB = STUB.replace("select nullif(current_setting('request.jwt.claim.sub', true), '')::uuid",
                    "select coalesce(nullif(current_setting('request.jwt.claim.sub', true), ''), (nullif(current_setting('request.jwt.claims', true), '')::jsonb ->> 'sub'))::uuid")
srv = pgserver.get_server(tempfile.mkdtemp(prefix='morphix_api_'))
uri = srv.get_uri()
conn = psycopg.connect(uri, autocomplete=None) if False else psycopg.connect(uri, autocommit=True)
conn.execute(STUB)
for f in sorted(glob.glob(os.path.join(HERE, '..', 'migrations', '*.sql'))):
    conn.execute(open(f, encoding='utf8').read())
conn.execute("create role authenticator login noinherit password 'pw'; grant anon, authenticated, service_role to authenticator;")
conn.execute("grant select on public.plans to anon; grant all on all tables in schema public to service_role;")

users = {}
for name, em in [('ana', 'ana@teste.com'), ('bruno', 'bruno@teste.com'), ('maria', 'maria@teste.com')]:
    uid = str(conn.execute("insert into auth.users(email, raw_user_meta_data) values (%s, %s::jsonb) returning id", (em, json.dumps({'full_name': name.capitalize()}))).fetchone()[0])
    ws = str(conn.execute("select default_workspace_id from public.user_settings where user_id=%s", (uid,)).fetchone()[0])
    users[name] = {'id': uid, 'ws': ws, 'email': em}
conn.execute("insert into public.workspace_members(workspace_id,user_id,role) values (%s,%s,'member')", (users['ana']['ws'], users['maria']['id']))
conn.execute("update public.subscriptions set plan_code='free' where true")

# URI do PostgREST (mesmo socket do pgserver)
host = uri.split('host=')[1].split('&')[0] if 'host=' in uri else '/tmp'
db_uri = f"postgres://authenticator:pw@/postgres?host={host}"
env = dict(os.environ, PGRST_DB_URI=db_uri, PGRST_DB_SCHEMAS='public', PGRST_DB_ANON_ROLE='anon', PGRST_JWT_SECRET=SECRET, PGRST_SERVER_PORT='3000', PGRST_SERVER_HOST='127.0.0.1')
rest = subprocess.Popen([PGRST], env=env, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
try:
    for _ in range(60):
        try:
            urllib.request.urlopen('http://127.0.0.1:3000/plans', timeout=1).read(); break
        except Exception:
            time.sleep(0.5)
    else:
        print(rest.stdout.read(2000).decode()); sys.exit('PostgREST não subiu')
    tenv = dict(os.environ, JWT_SECRET=SECRET, USERS=json.dumps(users), INDEX_HTML=os.path.abspath(INDEX), I18N_DIR=os.path.abspath(os.path.join(os.path.dirname(INDEX), 'i18n')), PG_URI=uri)
    r = subprocess.run(['node', os.path.join(HERE, 'api', 't_api.js')], env=tenv)
    sys.exit(r.returncode)
finally:
    rest.terminate()
