# MORPHIX SaaS: banco de dados e segurança

- `supabase/migrations/`: SQL versionado (aplicar de 0001 a 0007).
- `supabase/tests/run_tests.py`: sobe um PostgreSQL local, simula o Supabase (auth, storage, papéis) e testa RLS, estoque, limites de plano e finanças.
  Requisitos: `pip install pgserver "psycopg[binary]"`. Execute: `python supabase/tests/run_tests.py`.
- `docs/01-auditoria-e-plano.md`: auditoria, decisões, status das fases e passo a passo de configuração.
- `.env.example`: variáveis de ambiente (nunca coloque a `service_role` no frontend).
