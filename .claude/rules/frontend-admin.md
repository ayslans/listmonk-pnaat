---
paths:
  - "static/**"
  - "tests/**"
  - "cmd/views.go"
---

# Frontend do admin e E2E

Complementa `CLAUDE.md`. Vale para `static/` e `tests/`.

## Estrutura

- Páginas SSR: template Go em `static/admin/views` (ex.: `static/admin/views/lists.html`), blocos reutilizáveis em `static/admin/partials`. O handler renderiza com `c.Render` e `newAdminView` (`cmd/views.go`).
- Comportamento: um módulo por página em `static/admin/assets/js/views`, registrado com `Alpine.data('<nome>View', component)` (modelo: `static/admin/assets/js/views/lists.js`) e carregado pela tag `<script type="module">` no fim do template.
- Utilitários compartilhados: `api()`, `i18n`, `urls` e `config` em `static/admin/assets/js/main.js`; helpers puros em `static/admin/assets/js/utils.js`. Reaproveite antes de criar.
- Estilos em `static/admin/assets/css/style.css`; ícones no sprite `static/admin/assets/static/icons.svg`, gerado a partir de `static/admin/icons.txt`.
- Build: `static/admin/build.mjs` (Bun) gera o dist, que o stuffbin embute em `/admin/static`. Módulo novo em `static/admin/assets/js/views` vira entrada automaticamente.
- Editor visual: projeto React e vite separado em `static/admin/assets/js/email-builder`, com `bun.lock` próprio. Altere só quando a tarefa for do editor.

## Regras

- Toda chamada à API passa por `api(name, uri, method, data)`: ela controla o estado de carregamento e mostra o erro do servidor em toast. Não use `fetch` direto para `/api`.
- Toda string visível vem de i18n: no template, `.L.T "chave"`; no JS, `i18n.t` ou `i18n.ts`, com a chave listada em `static/admin/i18n.txt` (sem isso, o JS mostra a chave crua).
- Ternário para atribuição e retorno simples; nunca aninhado. Prefira desestruturação, spread e funções curtas, como `makeFormFromList` em `static/admin/assets/js/views/lists.js`.
- Sem framework novo, sem bundler novo, sem TypeScript fora do editor visual. Alpine e Oat bastam.
- Dado do usuário no DOM só por binding do Alpine (`x-text`) ou `escapeHTML`. HTML rico passa por DOMPurify. Nunca `x-html` ou `innerHTML` com dado cru.
- Visibilidade por permissão no template (`.Can`, `.CanManageList`) é só cosmética: a permissão real fica na rota em `cmd/handlers.go`.
- Ação destrutiva pede confirmação com `u.confirm(...)` antes da chamada.
- Dependência nova só com versão fixada no `bun.lock` do pacote; o build usa `--frozen-lockfile`.

## Build e verificação

- Não há Bun no Windows nem na WSL. Compile no ambiente de dev (`make run-dev-docker`, depois `make build-frontend`) ou pela imagem de produção (`$DC build app`, pesado).
- Ícone novo: adicione o nome em `static/admin/icons.txt` e regenere no ambiente de dev com `make build-icons` (exige rede). Versione o `static/admin/assets/static/icons.svg` resultante: a imagem de produção não regenera ícones.

## E2E (Playwright)

- Specs em `tests/specs`, um arquivo por área do admin. Helpers em `tests/helpers.js`.
- Fluxo novo ou alterado no admin ganha ou atualiza spec no mesmo trabalho.
- A suíte apaga e reinstala o banco configurado e encerra processos do listmonk (`tests/README.md`). Rode só no ambiente de dev, contra o banco `listmonk-dev`. Nunca contra a stack de `docker-compose.prod.yml`.
- Comando, dentro do container de dev (apaga o banco configurado): `make build-frontend && make build && cd tests && bun install && bun playwright install --with-deps chromium && bun run test`.
