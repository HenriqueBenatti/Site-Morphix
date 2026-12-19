# MORPHIX · Ideas into Objects.

Plataforma de gestão para negócios de impressão 3D.

## Módulos

- **Início:** resumo financeiro e análise (BI) com filtros por dia, semana, mês e ano.
- **Lançar e Histórico:** receitas e despesas, com vínculo de vendas ao produto.
- **Preços:** calculadora de custo e precificação.
- **Catálogo:** produtos com fotos, SKU, status e histórico de precificação.
- **Estoque:** rolos de filamento, baixa por impressão, perdas e alertas.
- **Parcelas e Relatórios:** investimento da impressora e exportação em CSV.

## Estrutura

- `index.html`: aplicativo em um único arquivo (HTML, CSS e JavaScript).
- `assets/`: logotipo (símbolo, versão horizontal e ícone do app).

## Onde ficam os dados

Fora do Claude (por exemplo, no GitHub Pages), o app grava tudo no próprio navegador de quem usa
(IndexedDB), sem conta e sem servidor. Cada pessoa vê só os próprios dados, neste aparelho e neste navegador.

- Faça backups em **Relatórios → Backup dos dados** (exporta e restaura um arquivo JSON, com as fotos).
- Limpar os dados do navegador apaga as informações. Sem backup, não há como recuperar.
- Para sincronizar entre aparelhos ou ter contas de usuários, é preciso ligar um banco de dados na nuvem
  (por exemplo Supabase ou Firebase). A camada de armazenamento está isolada na função `localBackend`.

## Instalar como aplicativo

- **Android (Chrome):** menu ⋮ → Instalar app (ou Adicionar à tela inicial).
- **iPhone (Safari):** Compartilhar → Adicionar à Tela de Início.

O arquivo `sw.js` guarda uma cópia para abrir mesmo sem internet (sempre busca a versão nova quando há conexão).
Para gerar um APK, use https://www.pwabuilder.com com o endereço do site publicado.

O ícone do app está na pasta `icons/` e o `manifest.webmanifest` define nome e cores.

## Publicar no GitHub Pages

Settings → Pages → Branch `main` → pasta `/ (root)`.

## Identidade

Obsidian `#111820` · Graphite `#263747` · Mint `#00C2A8` · Silver `#E8EDF2`.
Fontes: Sora (títulos) e Inter (textos).
