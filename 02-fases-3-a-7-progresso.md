# MORPHIX SaaS · Progresso das fases 3 a 7 (21 a 23/12/2026)

## O que foi implementado
| Fase | Entrega | Situação |
|---|---|---|
| 3 · Contas | Cadastro (nome, e-mail, senha, idioma), login, sair, recuperação de senha, tela de nova senha, confirmação de e-mail, sessão que persiste, tela **Conta** (nome, idioma, trocar senha, espaço e plano), proteção: sem login não carrega nenhum dado | Código pronto e testado com Supabase **simulado** |
| 3 · Nuvem | `supabaseBackend` no mesmo formato do adaptador local: gravação só é confirmada depois que o servidor responde, atualização em tempo real entre aparelhos, recarga ao voltar para a aba, fotos em bucket privado com link assinado | Idem |
| 7 · Idiomas | Camada i18n (`i18n/pt-BR.js`, `i18n/en.js`), idioma salvo no perfil da conta, moeda e data seguem o idioma. Traduzidos: **menu, telas de conta/login/recuperação e tela Conta** | **Parcial** |
| 8 · Testes | Banco: 120 testes. Frontend: cerca de 145 verificações (modo local, Claude e nuvem simulada) | Passam |
| Base | Migration `0008_app_docs`: guarda os dados do app atual na nuvem, por workspace, com RLS | Testada no PostgreSQL local |

## O que ainda NÃO está pronto (para não haver surpresa)
- **Módulos relacionais na interface** (várias impressoras, produção com status e falhas, movimentações de estoque, vendas/despesas/receitas nas tabelas novas): o banco está pronto e testado (migrations 0002 a 0005), mas as telas atuais ainda gravam na tabela de ponte `app_docs`. A migração módulo a módulo é a próxima etapa.
- **Idiomas:** o restante dos textos do app (~230) continua em português. Ao trocar para inglês, menu e conta mudam, o resto não.
- **Freemium na interface:** os limites do plano valem no banco para as tabelas relacionais; a tela de planos/uso ainda não existe. A tabela de ponte não tem limite por plano.
- **Convites de equipe e Google OAuth:** estrutura de papéis pronta; telas e provedor ficam para depois.
- **Nada disso foi testado contra um Supabase real**, porque não tenho acesso ao seu projeto. O que foi testado: o banco em PostgreSQL de verdade (migrations, RLS) e o app contra um Supabase simulado.

## Como ligar (10 minutos)
1. Crie o projeto no supabase.com e rode as migrations `0001` a `0008` em ordem (SQL Editor).
2. Authentication → Providers → Email ligado, com *Confirm email*. Authentication → URL Configuration: *Site URL* e *Redirect URLs* com o endereço do site (e `http://localhost:3000`).
3. Abra `config.js` e preencha `supabaseUrl` e `supabaseAnonKey` (Project Settings → API → *anon public*). **Nunca** a `service_role`.
4. Publique na Vercel (ou GitHub → Vercel). Enquanto `config.js` estiver vazio, o site continua no modo local de antes.

## Roteiro de teste na primeira vez (com o Supabase real)
1. Criar conta → chega o e-mail de confirmação → tocar no link → o site abre logado.
2. Cadastrar um produto e um lançamento. Sair e entrar de novo: continuam lá.
3. Abrir em outro aparelho, entrar com a mesma conta: os dados aparecem.
4. Criar uma segunda conta (outro e-mail): não deve ver nada da primeira.
5. Adicionar uma foto em um produto, sair, entrar: a foto continua.
6. Esqueci minha senha → e-mail → nova senha → entra.
7. Trocar idioma em Conta → menu muda e o idioma permanece ao reabrir.
Se algum passo falhar, me mande o texto do erro (print do console do navegador ajuda).

## Segurança, em resumo
Chave anon no site (pública por desenho) + RLS em todas as tabelas + fotos em bucket privado com link que expira em 1 h. Senhas ficam só no Supabase Auth. A `service_role` nunca entra no código do site.

## Pontos conhecidos
- Se duas pessoas editarem o mesmo registro ao mesmo tempo, vale o último salvamento.
- A confirmação de e-mail depende do remetente padrão do Supabase (limite baixo de e-mails por hora); para produção, configure um SMTP próprio.
- O modo "Experimentar sem conta" guarda dados só no aparelho e não migra para a conta.
