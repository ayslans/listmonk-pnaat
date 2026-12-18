# CLAUDE.md

Regras para assistentes de código neste repositório. Este arquivo é o índice e o núcleo. Detalhes por área, carregados conforme os arquivos tocados:

- `.claude/rules/backend-go.md`: Go, SQL, migrações, permissões, i18n, testes.
- `.claude/rules/frontend-admin.md`: admin SSR, Alpine, Bun, Playwright.
- `.claude/rules/deploy.md`: Docker, compose, Caddy, Tailscale, backup.

Em conflito, este arquivo vence. Para ferramentas que leem `AGENTS.md`, aponte para este arquivo em vez de duplicar o conteúdo.

## Visão geral

- listmonk v7: gerenciador de newsletters e listas, self-hosted. Módulo Go github.com/knadh/listmonk.
- O upstream parou de aceitar contribuições em novembro de 2026. Toda correção é local e fica aqui.
- A pasta não está sob git. Não rode `git init`, commit ou push sem pedido explícito.
- Em produção: Docker na WSL, cerca de 450 destinatários, Gmail pessoal por SMTP (seção Produção).
- Stack: Go 1.27.3 (`go.mod`), Echo v5, sqlx com lib/pq, goyesql (SQL nomeado), koanf (TOML, env e tabela `settings`), stuffbin (assets embutidos no binário), Postgres 17.
- Admin: SSR com html/template do Go, Alpine.js e Oat, empacotado por Bun (`static/admin/build.mjs`). Editor visual de e-mail em React com vite (`static/admin/assets/js/email-builder`).
- Arquitetura: **monólito em camadas**, um binário, um processo. O envio de campanhas é um worker único em memória. Não é hexagonal, nem microsserviços, nem orientado a eventos. Não introduza esses estilos.

## Mapa do repositório

| Caminho | Papel |
|---|---|
| `cmd/` | Pacote main. Wiring (`cmd/main.go`, `cmd/init.go`), rotas e middlewares (`cmd/handlers.go`), handlers por recurso (`cmd/lists.go`, `cmd/subscribers.go`, `cmd/campaigns.go`), páginas SSR (`cmd/views.go`), rotas públicas (`cmd/public.go`), MCP (`cmd/mcp.go`), migrações registradas (`cmd/upgrade.go`) |
| `internal/core/` | Regras de negócio e CRUD. Devolve echo.HTTPError com mensagem i18n |
| `internal/manager/` | Motor de campanhas: lotes, janela deslizante, checkpoint do último assinante. Interfaces `Store` e `Messenger` |
| `internal/messenger/` | Backends de envio: `internal/messenger/email` (SMTP) e `internal/messenger/postback` (HTTP) |
| `internal/auth/` | Sessões no Postgres, tokens de API, OIDC, RBAC. Permissões em `internal/auth/models.go`. A lógica de TOTP fica em `cmd/auth.go` (pquerna/otp) |
| `internal/migrations/` | Uma função idempotente por versão |
| `internal/` (demais) | bounce, media, subimporter, notifs, i18n, urlsign, captcha, throttle, events, buflog, tmptokens, utils |
| `models/` | Structs de domínio; `models/queries.go` liga cada query nomeada a um campo |
| `queries/` | SQL por recurso, no formato goyesql (`-- name: get-lists`) |
| `schema.sql` | Schema completo de instalação nova, com settings padrão |
| `permissions.json` | Catálogo de permissões exibido no editor de papéis |
| `i18n/` | Traduções. `i18n/en.json` é a base e o fallback |
| `static/admin/` | Admin: `static/admin/views`, `static/admin/partials`, `static/admin/assets/js` (um módulo por página em `static/admin/assets/js/views`). O dist é gerado |
| `static/public/`, `static/email-templates/` | Páginas públicas e templates de e-mail do sistema |
| `tests/` | E2E Playwright (`tests/specs`) |
| `docs/swagger/collections.yaml` | Contrato OpenAPI da API |
| `dev/` | Ambiente de desenvolvimento em Docker (`dev/docker-compose.yml`) |
| `deploy/`, `docker-compose.prod.yml` | Produção local (imagem própria, Caddy, Tailscale, backup, testes) |

Não altere sem pedido explícito: `Dockerfile`, `docker-compose.yml`, `docker-entrypoint.sh`, `.dockerignore`, `.goreleaser.yml` (release do upstream). Em `.github/workflows` há só `.github/workflows/pages.yml`, que publica a página do projeto (`pages/`) no GitHub Pages; os workflows do upstream foram removidos.

## Fluxo de dados

1. Requisição HTTP chega ao Echo (`initHTTPServer` em `cmd/init.go`). Middlewares de `cmd/handlers.go`: RemoveTrailingSlash, CORS, `a.auth.Middleware` (sessão ou token de API), `auth.Perm` e `hasID`.
2. Handler `func (a *App) X(c *echo.Context) error` em `cmd/`: `auth.GetUser(c)`, `user.HasListPerm`, `c.Bind`, validação, chamada a `a.core`.
3. `internal/core` executa `c.q.<Query>` (`models.Queries`, SQL de `queries/`) no Postgres. Falha vira echo.HTTPError com texto i18n.
4. Resposta JSON `okResp{data}`; erros por `a.handleHTTPErr`. Páginas do admin passam por `a.adminPage` e `c.Render` com templates de `static/admin/views`.
5. Envio: campanha `running` é varrida a cada 5 s pelo `internal/manager` via `manager.Store` (adaptador em `cmd/manager_store.go`). Assinantes vêm em lotes após `last_subscriber_id`, o template é renderizado e entregue a um `manager.Messenger`. `UpdateCampaignCounts` grava o checkpoint: reinício retoma sem reenviar.
6. MCP: `/api/mcp` (`cmd/mcp.go`) chama os mesmos handlers HTTP. A permissão efetiva é a do handler.
7. Configuração: no boot, `config.toml` e env `LISTMONK_*` (koanf; `__` vira aninhamento). Depois, a tabela `settings`, editada por `/api/settings`, que recarrega o app (adiado se houver campanha em andamento: a resposta traz `needs_restart` e a mudança só vale após reinício manual pelo painel; ver `handleSettingsRestart` em `cmd/settings.go`).
8. Cron (`initCron` em `cmd/init.go`): refresh das materialized views (com `app.cache_slow_queries`) e VACUUM.
9. Assinante externo: link assinado (`internal/urlsign`) leva à rota pública (`cmd/public.go`), que chama o core.

## Comandos

Ambiente: Windows com WSL Ubuntu. Na WSL há Docker e make; não há Go nem Bun. O Bash do Git para Windows está quebrado: use PowerShell ou `wsl -e sh -c "cd /mnt/c/Users/<usuario>/Desktop/listmonk-master && <comando>"`.

```sh
# Go sem toolchain local (na WSL, na raiz). CGO desligado: a imagem alpine não tem gcc.
GO='docker run --rm -e CGO_ENABLED=0 -v listmonk-gomod:/go/pkg/mod -v "$PWD":/src -w /src golang:1.27.3-alpine'
eval "$GO go test ./..."
eval "$GO go vet ./..."
eval "$GO gofmt -l cmd internal models"          # saída vazia = formatado

# Ambiente de dev completo (Go, Bun, Postgres, MailHog)
make build-dev-docker && make run-dev-docker
make dist        # dentro do container: frontend + Go + stuffbin
make test        # dentro do container: go test ./...
# E2E, dentro do container de dev. APAGA o banco configurado: nunca na produção.
make build-frontend && make build && cd tests && bun install && bun playwright install --with-deps chromium && bun run test

# Produção (na WSL, na raiz)
DC="docker compose -f docker-compose.prod.yml --env-file deploy/.env"
$DC build app            # pesado: só com memória livre
$DC up -d --no-build
$DC ps && $DC logs -f --tail 100 app

# Testes de documentação (PowerShell no Windows, na raiz) e de deploy (WSL)
pwsh -File deploy/tests/claude-md.ps1
pwsh -File deploy/tests/readme.ps1
sh deploy/tests/allowlist.sh        # na WSL, com a stack no ar
```

## Regras obrigatórias

Aplicam-se agora a todo código novo ou alterado. Cada regra cita onde o padrão já existe.

### Arquitetura e design

- Handler em `cmd/` é método de `*App` e fica fino: bind, permissão, validação, chamada ao core, resposta. Sem SQL e sem regra de negócio (modelo: `UpdateList` em `cmd/lists.go`).
- Regra de negócio e acesso a dados ficam em `internal/core` ou no pacote `internal/*` do subsistema. O core não recebe `*echo.Context`.
- Responsabilidade única por pacote e por arquivo de recurso. Recurso novo ganha seu par `cmd/<recurso>.go`, `internal/core/<recurso>.go`, `queries/<recurso>.sql`.
- Dependências entram por construtor (`core.New(&core.Opt{...}, &core.Hooks{...})`) e são ligadas só em `cmd/init.go` e `cmd/main.go`. Não crie variável global nova. Não leia `ko` dentro de `internal/*` (exceto migrações).
- Interfaces pequenas, declaradas no consumidor (`manager.Store`, `manager.Messenger`, `media.Store`). Nova forma de envio é um novo `Messenger` em `internal/messenger`, registrado em `cmd/init.go`, sem editar o manager (aberto para extensão, fechado para modificação).
- Implementação de interface cumpre o contrato inteiro: `Push` não bloqueia indefinidamente, `Close` libera recursos, erros voltam como `error` e nunca como `panic`.
- Contextos delimitados de fato são os pacotes de `internal/` (campanhas, assinantes e listas no core, envio no manager, bounces, mídia, importação). Hoje core, manager, bounce e subimporter não se importam entre si (só utilitários e `internal/media`); mantenha assim e faça a ponte em `cmd/`, como `cmd/manager_store.go` liga manager e core.
- Lei de Demeter: handler fala com `a.core`, não com `a.core` e depois com o banco. Composição por campos e embedding; Go não tem herança.
- Padrões já em uso, reaproveite antes de inventar: construtor com `Opt` ou `Config`, callbacks por `Hooks`, strategy (`Messenger`, `media.Store`), adapter (`cmd/manager_store.go`). Campos de struct ficam não exportados quando só o pacote os usa (encapsulamento, como em `core.Core`).
- Use a linguagem do código: subscriber, list, campaign, template, subscription, bounce, messenger, media, role. Não crie sinônimos nem renomeie conceitos.
- YAGNI: não crie camada service ou repository, interface com implementação única sem consumidor que troque, generics ou reflection especulativos.

### Estilo de código

- Alto nível, baixa abstração sintática: código direto e legível, sem metaprogramação nem indireção desnecessária.
- Early return em toda validação e erro. Sem `else` depois de `return`.
- Funções curtas: se passar de cerca de 40 linhas ou misturar níveis de abstração, extraia.
- Ternário: Go não tem. Faça atribuição padrão seguida de `if` curto, ou uma função auxiliar pequena. Nunca encadeie condições para simular ternário aninhado.
- JS do admin: use ternário para atribuição e retorno simples, como `list.id ? list.name : ...` em `static/admin/assets/js/main.js`. Nunca aninhe ternários.
- DRY com critério: extraia na terceira repetição real. Reaproveite helpers existentes (`strHasLen`, `stdInputMaxLen`, `makeSearchQuery`, `pqErrMsg`).
- Imutabilidade: core recebe e devolve structs de `models` por valor, como `UpdateList(id int, l models.List)`. Não mute config global em tempo de execução; mudança de setting passa por `/api/settings` e reload.
- Programação defensiva: valide limites, enums e IDs na borda; trate `sql.ErrNoRows` como 404; nunca ignore `error` em silêncio (o padrão `_ =` só onde o código atual já aceita falha, como `RefreshMatViews`).
- Comentário diz o porquê; o nome diz o quê. gofmt sempre.

### Segurança

- Rota autenticada nova usa `pm(handler, perms...)` (alias de `a.auth.Perm`) ou checa `user.HasListPerm` no handler, como em `cmd/lists.go`. Permissão nova vai em `internal/auth/models.go` e em `permissions.json`.
- Rota pública nova também entra no `@public` de `deploy/Caddyfile` e em `deploy/tests/allowlist.sh`. Rotas `/admin` e `/api` privadas nunca entram.
- Valide toda entrada no handler (tamanho, enum, formato) antes do core. SQL sempre parametrizado.
- Consulta arbitrária de assinantes exige `subscribers:sql_query`, passa por `sanitizeSQLExp` e roda em transação somente leitura (`internal/core/subscribers.go`).
- HTML de usuário: html/template (auto-escape) no servidor; `escapeHTML` ou DOMPurify no JS. Nunca `innerHTML` com dado cru.
- Segredos nunca em código, config versionado, log ou mensagem de erro. O app os lê por `LISTMONK_*_FILE` (`docker-entrypoint.sh`); os arquivos ficam em `deploy/secrets` (ignorado). A senha SMTP fica na tabela `settings`: todo dump é sensível.
- Links enviados a assinantes são assinados (`security.signed_links`). Não crie link externo sem assinatura.
- Mudança que amplia a superfície pública (rota, webhook, OIDC) exige listar no relatório o que passa a ser alcançável pelo Funnel e o que impede abuso.

### Dados e consistência

- SQL só em `queries/`, com parâmetros posicionais, registrado em `models/queries.go`. Nunca concatene entrada do usuário em SQL.
- Escrita em mais de uma tabela é atômica: um statement com CTE (padrão das queries existentes) ou uma transação sqlx.
- Mudança de schema: altere `schema.sql` e crie a migração idempotente em `internal/migrations`, registrada em `migList` de `cmd/upgrade.go` (detalhes em `.claude/rules/backend-go.md`).

### Qualidade e testes

- Correção de bug e lógica pura: escreva o teste que falha antes do código (TDD).
- Pirâmide: unitário table-driven ao lado do código (`cmd/settings_validation_test.go`, `internal/manager/message_test.go`, `models/common_test.go`); integração com Postgres no ambiente de dev; E2E Playwright para fluxo do admin (`tests/specs`).
- Meta objetiva: lógica nova sem banco (validação, parsing, cálculo) com pelo menos 70% de cobertura de linhas (`go test -cover`). Pacote com testes não perde cobertura. Método do core que só executa query e handler novo são cobertos por spec Playwright ou teste com httptest. Hoje `internal/core` não tem testes: não invente mock de banco para ele.
- Antes de declarar pronto: `go vet`, `gofmt -l`, `go test ./...` e o teste de deploy afetado. Relate os comandos e o resultado.
- API alterada: atualize `docs/swagger/collections.yaml` no mesmo trabalho.
- REST como o código já faz: GET lê, POST cria, PUT substitui, PATCH altera parcialmente, DELETE remove; sucesso em 200 com `okResp{data}`; erro em 400 (entrada), 403 (permissão), 404 (não encontrado) ou 500 (banco), com mensagem i18n.
- Refatoração contínua: ao tocar um arquivo, corrija o problema local que atrapalha a tarefa (nome, função longa, duplicação) sem reescrever o módulo. Dívida maior vai para o relatório, não para a mesma mudança.
- Privacidade por design: dado pessoal novo de assinante entra na exportação e na remoção controladas por `privacy.allow_export`, `privacy.exportable` e `privacy.allow_wipe`. Não registre IP nem rastreie além do que `privacy.record_optin_ip`, `privacy.individual_tracking` e `privacy.disable_tracking` permitem.
- Dependência nova: só com justificativa, versão fixa em `go.mod` ou no `bun.lock` correspondente, instalada com `--frozen-lockfile` no build.

### Observabilidade

- Log pelo `log.Logger` injetado (`a.log`, `c.log`), que escreve no stdout e no buflog visível em `/admin/settings/logs`. Formato: `"error <verbo> <recurso>: %v"`.
- Logue a causa técnica no servidor e devolva ao cliente só a mensagem i18n.
- `/health` continua sem auth e sem I/O (`HealthCheck` devolve `okResp{true}`). Não acrescente checagem de banco ou SMTP: o healthcheck do compose reiniciaria o app por falha externa.

## Diretrizes de evolução

Não aplicar agora. Adote só quando o gatilho ocorrer, e proponha ao usuário antes.

| Prática | Gatilho que justifica |
|---|---|
| git, revisão por pull request | Primeira alteração em código Go ou frontend: proponha `git init` |
| CI/CD com GitHub Actions, automação de pipeline | Repositório em git com remoto |
| Registry de imagem, GitOps | Segundo host ou produção fora deste PC |
| `golangci-lint` | CI existir; até lá, `go vet` e `gofmt` |
| Testes de contrato com `docs/swagger/collections.yaml` | Integrador externo consumindo a API |
| Chave de idempotência em POST | Cliente externo com retry automático |
| Logs estruturados (slog JSON), métricas, tracing | Mais de uma instância ou agregador de logs |
| Cache distribuído | Mais de uma instância ativa; hoje bastam as materialized views |
| Filas externas, workers de envio separados | Volume que um processo não atende; hoje canais em memória e estado no Postgres |
| DevSecOps: varredura de dependências e vulnerabilidades (govulncheck, scanner de imagem) | CI existir, ou aviso de segurança numa dependência fixada em `go.mod` ou `bun.lock` |
| Escala vertical (mais CPU e memória para a WSL) | Build ou envio limitado por recurso; ajuste `.wslconfig`, sem mudar código |
| Escala horizontal, balanceamento de carga | Carga web acima de uma instância; réplicas extras só com `--passive` (não enviam) |
| Alta disponibilidade, réplica do Postgres, DR multi-região | Exigência formal de disponibilidade; hoje backup diário com cópia externa |
| Circuit breaker no envio | Mais de um provedor SMTP; hoje `app.max_send_errors` pausa a campanha |
| Rate limiting na borda (Caddy) | Abuso observado nas rotas públicas; hoje captcha e throttle de opt-in |
| Feature flags | Mudança local arriscada que precise ser desligada sem rebuild; use a tabela `settings` |
| Canary, blue-green | Mais de um host; hoje backup antes do upgrade e retorno à tag anterior |
| Orquestração (Kubernetes, Swarm), IaC de nuvem | Mais de um host ou infraestrutura em nuvem |
| Clean Architecture completa, DDD tático, hexagonal | Core precisar trocar o Postgres nos testes ou crescer além de um time |
| CQRS, Event Sourcing, Saga, microsserviços | Domínio distribuído entre serviços e bancos. Nunca neste monólito |
| BDD formal (Gherkin) | Critérios de aceite escritos por quem não programa; hoje as specs Playwright descrevem o comportamento |
| Programação reativa | Não se aplica; concorrência por goroutines e canais |

## Produção

Detalhes em `.claude/rules/deploy.md` e `deploy/README.md`. Inegociáveis:

- Nunca exponha `/admin`, a API privada ou o Postgres. O app publica só em `127.0.0.1:${APP_HOST_PORT}`; o Funnel alcança apenas a allowlist do Caddy.
- Nunca use a tag `latest`. Imagens com versão fixa.
- Respeite a cota do Gmail: janela de 250 envios em 24h, `app.concurrency` 1, `app.message_rate` 1. Testes, opt-ins e notificações também contam na cota.
- A janela é fixa, ancorada no início do app e em memória (`internal/manager/manager.go`, `internal/manager/pipe.go`): reiniciar o app zera o contador, e o pior caso são 2x250 em 24h. Divida a lista em campanhas de no máximo 225 destinatários, em dias diferentes, e não reinicie o app durante um envio. Teste reinício no meio da campanha só numa lista de 2 ou 3 endereços.
- O caddy fica só na rede `internal` (sem `network_mode`, sem porta publicada, `admin off`); o tailscale o alcança em `http://caddy:8080`.
- Nunca altere `app.root_url` depois do primeiro envio. Links assinados ficam com `ttl` 0.
- Backup antes de qualquer upgrade ou migração: `$DC exec backup sh /backup.sh once`.
- Suba com `up -d --no-build`. Build só com memória livre (vite pesa na WSL de 5 GB).
- Nunca rode Playwright, `--install` sem `--idempotent` ou SQL manual de escrita contra o banco de produção.
- Não pare o app no meio de campanha sem necessidade. Se parar, use `$DC stop` (SIGTERM chega ao processo por `init: true` e `exec`).
