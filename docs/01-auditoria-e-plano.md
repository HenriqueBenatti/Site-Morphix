# MORPHIX SaaS · Fase 1: auditoria e plano técnico

Data: 21/12/2026 · Site atual: https://morphix-phi.vercel.app/

## 1. Auditoria do projeto atual

| Item | Situação encontrada |
|---|---|
| Framework | **Nenhum.** JavaScript puro, sem build, em um único `index.html` (130 KB, ~380 linhas de JS, 123 funções). |
| Bibliotecas externas | Nenhuma. Gráficos são SVG desenhados pelo próprio código. Só carrega fontes do Google (Sora e Inter). |
| Hospedagem | Vercel (arquivo estático) + PWA (`manifest.webmanifest`, `sw.js`, ícones). |
| Armazenamento | Navegador de cada pessoa (IndexedDB), sem conta e sem nuvem. |
| Camada de dados | Já isolada em um adaptador (`db.doc().set/update/delete`, `db.collection().onSnapshot`, `assets.upload`). É a "emenda" certa para trocar o IndexedDB pelo Supabase. |
| Coleções atuais | `mov` (financeiro), `prod` (catálogo/precificação), `rolo` e `uso` (estoque), `ped` (pedidos), `cli` (clientes), `cfg` (meta, manutenção). |
| Textos | ~236 textos em português escritos direto no código, **sem i18n**. |
| Identidade visual | Pronta (cores, Sora/Inter, logo, ícone, menu responsivo). Deve ser preservada. |
| Funcionalidades úteis já prontas | Financeiro, calculadora de preços, catálogo com fotos, estoque com baixa, pedidos e fila, clientes, BI com filtros, backup, tutorial, instalação como app. |

### Lacunas em relação ao prompt-mestre

| Requisito | Hoje | O que falta |
|---|---|---|
| Contas e multiusuário | Não existe | Auth, perfis, workspaces, papéis |
| Nuvem e outro dispositivo | Não existe | Supabase Postgres + Storage |
| Várias impressoras | Só 1 "Máquina" em cfg | Módulo de impressoras, manutenção por máquina, estados |
| Produção | Registro simples de uso de filamento | `print_jobs` com status, resultado, falhas e desperdício |
| Estoque com livro | Saldo alterado direto | Movimentações imutáveis (compra, consumo, ajuste, perda, correção) |
| Snapshots de custo | Parcial (itens de venda não congelam custo) | Congelar custo em impressões e itens de venda |
| Planos Free/Pro | Não existe | Tabelas de planos/assinaturas e limites no backend |
| Idiomas pt-BR e en | Só português fixo no código | Camada i18n e arquivos de tradução |
| Auditoria | Não existe | `audit_logs` |

## 2. Decisões técnicas (e justificativas)

1. **Frontend: manter JavaScript puro, sem framework.** O prompt manda preservar o que existe e não trocar tecnologia sem justificativa. Trocar por React/Vue agora aumentaria o risco de perder funcionalidades e atrasaria tudo. A evolução será dividir o `index.html` em módulos ES (`/js/auth.js`, `/js/i18n.js`, `/js/api.js`...) servidos como arquivos estáticos pela Vercel, sem etapa de build. Se mais adiante for preciso um framework, o banco e a API já estarão prontos.
2. **Supabase JS embutido no projeto** (arquivo copiado para `/vendor`, versão fixa), em vez de depender de CDN. Menos risco e funciona offline no PWA.
3. **Adaptador de dados novo (`supabaseBackend`)** no mesmo formato do adaptador atual. As telas existentes continuam funcionando e vão sendo migradas módulo a módulo para consultas relacionais.
4. **Banco: PostgreSQL do Supabase** com migrations SQL versionadas, **RLS em todas as tabelas** e **chaves compostas `(id, workspace_id)`**: um registro de um workspace *não consegue* apontar para registro de outro, nem por erro de código.
5. **Regras de negócio no banco**, não no frontend: saldo de estoque só muda por movimentação, finalizar impressão é uma função atômica (`finish_print_job`), limites do plano são triggers, permissões são políticas RLS. Esconder botão no frontend nunca é a única proteção.
6. **Começa limpo:** nenhum dado do armazenamento local é importado. O modo local atual continua existindo como "teste sem conta" até a decisão abaixo.

## 3. Modelo de dados (migrations em `supabase/migrations`)

`0001_core` perfis, workspaces, membros, planos, assinaturas, auditoria · `0002_operations` impressoras, manutenção, filamentos, movimentações, produtos, produção · `0003_sales_finance` clientes, pedidos, vendas, itens, receitas, despesas, views financeiras · `0004_rls` políticas · `0005_limits_audit_rpc` limites, auditoria, exportações · `0006_storage` buckets privados · `0007_grants` privilégios.

Tabelas pedidas no prompt: todas as 19 criadas. Extras para manter o que já existe: `customers`, `orders`, `product_pricing_history`.

### Definições financeiras (sem contar nada duas vezes)
- **Faturamento bruto:** soma dos itens das *vendas*.
- **Receita líquida:** vendas líquidas (bruto menos desconto e taxas) + *outras* receitas. A tabela `revenues` nunca recebe vendas.
- **Lucro bruto:** vendas líquidas menos o custo congelado dos itens vendidos.
- **Despesas operacionais:** todas, exceto *materiais* (já estão no custo do produto) e *equipamentos* (investimento).
- **Lucro líquido:** lucro bruto + outras receitas − despesas operacionais.
- **Fluxo de caixa:** só o que foi efetivamente recebido e pago (inclui materiais e equipamentos).

### Permissões
| Ação | Owner | Admin | Member |
|---|---|---|---|
| Ler dados do workspace | sim | sim | sim |
| Filamentos, produção, produtos, clientes, pedidos, vendas (criar/editar) | sim | sim | sim |
| Impressoras, manutenção, receitas, despesas (criar/editar) | sim | sim | não |
| Excluir registros | sim | sim | não |
| Convidar/remover membros | sim | sim (não owners) | não |
| Excluir workspace | sim | não | não |
| Ler auditoria | sim | sim | não |

### Planos (limites configuráveis no banco; -1 = ilimitado)
| | Free | Pro |
|---|---|---|
| Impressoras | 1 | 10 |
| Filamentos | 10 | 500 |
| Produtos | 25 | 1000 |
| Impressões por mês | 60 | ilimitado |
| Membros | 1 | 10 |
| Relatório financeiro exportável | não | sim |

Esses números são **valores iniciais meus**, para você ajustar: `update plans set limits = jsonb_set(limits,'{printers}','3') where code='free';`. O preço do Pro ficou em branco (a definir). Pagamentos não foram implementados, como pedido.

## 4. Status das fases

| Fase | Status |
|---|---|
| 1. Auditoria | **Concluída** (este documento) |
| 2. Infraestrutura (banco, RLS, migrations) | **Concluída e testada** localmente. Falta aplicar no *seu* projeto Supabase (passo a passo abaixo) |
| 3. Autenticação no frontend | Pendente (depende da chave do seu projeto) |
| 4. Módulos no frontend (impressoras, produção, filamentos, produtos, financeiro) | Pendente |
| 5. Dashboard com dados do banco | Pendente |
| 6. Freemium no frontend | Pendente (backend pronto) |
| 7. Idiomas pt-BR e en | Pendente |
| 8. Testes (UI, responsividade) | Banco: feito. Resto pendente |
| 9. Deploy Vercel | Pendente |

## 5. O que você precisa fazer (não invento valores)

1. Crie uma conta em **supabase.com** e um projeto novo (guarde a senha do banco).
2. Em **SQL Editor**, rode os arquivos de `supabase/migrations` **na ordem**, de 0001 a 0007 (um por vez; cada um deve terminar com "Success").
3. Em **Authentication → Providers**, deixe *Email* ligado e marque **Confirm email**.
4. Em **Authentication → URL Configuration**, coloque em *Site URL* `https://morphix-phi.vercel.app` e em *Redirect URLs* o mesmo endereço (e `http://localhost:3000` para testes).
5. Em **Project Settings → API**, copie **Project URL** e a chave **anon public**. A `service_role` **não** deve ser colada em lugar nenhum do site nem enviada no chat.
6. Na **Vercel → Settings → Environment Variables**, cadastre `SUPABASE_URL` e `SUPABASE_ANON_KEY` (modelo em `.env.example`).
7. Me envie a *Project URL* e a chave *anon public* (ambas públicas por desenho). Com elas eu faço a fase 3 em diante.

## 6. Decisões que preciso de você
- **Modo sem conta:** manter o modo local atual como "experimentar sem cadastro" (dados só no aparelho) ou exigir login sempre? Sugestão: manter, com aviso e convite para criar conta.
- **Limites do Free/Pro:** os números acima servem?
- **Convites de equipe:** a estrutura já existe; implementação de convites por e-mail fica para depois, como no prompt.

## 7. Critérios de aceite: situação
| # | Critério | Situação |
|---|---|---|
| 1-3 | Criar conta, entrar/sair, várias impressoras | Banco pronto; falta a tela (fase 3-4) |
| 4-6 | Registrar impressões, filamentos, receitas e despesas | Regras e RPC testadas no banco; falta a tela |
| 7-8 | Dados persistem e aparecem em outro dispositivo | Depende de aplicar no Supabase e ligar o frontend |
| 9 | Dois usuários sem acesso cruzado | **Testado no banco (RLS): passa** |
| 10 | pt-BR e en | Pendente (fase 7) |
| 11 | Dashboard com dados reais | Views prontas; falta ligar |
| 12 | Funcionalidades anteriores continuam | Preservadas (nenhum arquivo do app atual foi alterado) |
| 13 | Testes de RLS | **108 testes passam** (`python supabase/tests/run_tests.py`) |
| 14 | Deploy na Vercel | Pendente |
