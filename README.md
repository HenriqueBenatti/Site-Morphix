# MORPHIX · Ideas into Objects.

Plataforma de gestão para negócios de impressão 3D.

- `index.html`, `i18n/`, `vendor/`, `config.js`, `icons/`, `manifest.webmanifest`, `sw.js`: o site (estático, sem build).
- `supabase/migrations/`: banco de dados (rodar 0001 a 0008 em ordem). `supabase/tests/run_tests.py`: testes do banco.
- `docs/`: auditoria, plano e progresso. `.env.example`: variáveis (a chave anon vai em `config.js`; `service_role` nunca no site).
- Sem `config.js` preenchido, o app funciona em modo local (dados só no navegador).
- Biblioteca: @supabase/supabase-js 2.121.0 (arquivo em `vendor/`).
