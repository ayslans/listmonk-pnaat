# listmonk em produção com Docker na WSL: plano de implementação

> **Para agentes:** SUB-SKILL OBRIGATÓRIA: use superpowers:subagent-driven-development (recomendado) ou superpowers:executing-plans para implementar este plano tarefa a tarefa. Os passos usam checkbox (`- [ ]`).

**Objetivo:** subir o listmonk compilado desta pasta, com Postgres, proxy de rotas públicas, Tailscale Funnel e backup, por um único `docker compose`, e documentar operação e regras de engenharia.

**Arquitetura:** imagem multi-stage própria (Bun, depois Go com stuffbin, depois Alpine sem root). Compose com `app`, `db`, `tailscale`, `caddy` (no namespace de rede do tailscale) e `backup`. Apenas `127.0.0.1:9000` publicado no host; a internet chega só pelo Funnel, filtrado pelo Caddy.

**Stack:** Go 1.27.3, Bun 1.4.3, PostgreSQL 17, Caddy 2, Tailscale, Docker 29 com Compose 2.40 no Ubuntu da WSL2.

**Spec:** `docs/superpowers/specs/2026-12-14-producao-docker-wsl-design.md`

## Restrições globais

- Todo comando roda no shell do Ubuntu da WSL, na raiz `/mnt/c/Users/<usuario>/Desktop/listmonk-master`. A partir do PowerShell: `wsl -e sh -c "cd /mnt/c/Users/<usuario>/Desktop/listmonk-master && <comando>"`. O Bash do Git para Windows está quebrado nesta máquina; não usar.
- Atalho usado no plano: `DC` = `docker compose -f docker-compose.prod.yml --env-file deploy/.env`.
- A pasta não é repositório git: os passos de commit viram **checkpoint** (conferir arquivos e seguir). Não rodar `git init` sem pedido do usuário.
- Não alterar: `Dockerfile`, `docker-compose.yml`, `docker-entrypoint.sh`, `.goreleaser.yml`, `.dockerignore` da raiz, código Go e frontend.
- Versões fixas: `golang:1.27.3-alpine`, `oven/bun:1.4.3`, `alpine:3.22`, `postgres:17-alpine`, `caddy:2.10-alpine`, `tailscale/tailscale:v1.90` (ajustar para a tag estável mais recente desse formato no momento do build; nunca `latest`).
- `LISTMONK_VERSION` vem de `deploy/.env` (padrão `v7.0.0-local`).
- Nenhum segredo em arquivo versionável: segredos só em `deploy/secrets/*` (ignorado).
- Textos de documentação em português, sem travessão.

## Foco de revisão

1. Reinício do container ou da WSL no meio de uma campanha: a campanha retoma do último assinante, sem reenviar para quem já recebeu. Teste na Tarefa 7, passo 4.
2. Variações de rota tentando alcançar o admin pelo Funnel (`/admin/`, `/ADMIN`, `/api/settings`, `/api/public/../settings`, `/subscription/../admin`) retornam 404. Teste na Tarefa 3, passo 1.
3. Reinício com banco já populado: `--install --idempotent` não apaga nada. Teste na Tarefa 2, passo 6.
4. Pasta de backup do Windows indisponível: o dump local é gerado e o erro da cópia aparece no log, sem derrubar o serviço. Teste na Tarefa 4, passo 4.
5. Arquivo de segredo ausente: a stack não sobe (falha rápida) em vez de subir com senha vazia. Teste na Tarefa 2, passo 7.

---

### Tarefa 1: imagem própria

**Arquivos:**
- Criar: `deploy/Dockerfile`
- Criar: `deploy/Dockerfile.dockerignore` (o BuildKit usa este arquivo no lugar do `.dockerignore` da raiz, que exclui `Dockerfile*` e `docker-compose*`)

**Interfaces:**
- Produz: imagem com binário `/listmonk/listmonk` (assets embutidos), `/listmonk/config.toml` (cópia do sample), `/usr/local/bin/docker-entrypoint.sh`, usuário `app` UID/GID `1000`, diretório `/listmonk/uploads` pertencente a `1000:1000`, `EXPOSE 9000`, `ARG LISTMONK_VERSION`.

- [ ] **Passo 1: teste que falha.** Run: `docker build -f deploy/Dockerfile --build-arg LISTMONK_VERSION=v7.0.0-local -t listmonk-local:test . && docker run --rm --entrypoint ./listmonk listmonk-local:test --version`
  Esperado agora: FAIL (Dockerfile inexistente).

- [ ] **Passo 2: escrever `deploy/Dockerfile.dockerignore`.** Excluir: `**/node_modules`, `static/admin/dist`, `static/admin/assets/js/email-builder/dist`, `tests`, `docs`, `dev`, `uploads`, `deploy/secrets`, `deploy/.env`, `backups`, `listmonk` (binário na raiz), `.devcontainer`, `.github`.

- [ ] **Passo 3: escrever `deploy/Dockerfile` com três estágios.**
  - `frontend` (`oven/bun:1.4.3`): copia `static/` e `i18n/`; em `static/admin/assets/js/email-builder` roda `bun install --frozen-lockfile` e `bun --bun run build`; em `static/admin` roda `bun install --frozen-lockfile` e `bun run build`. Não roda `scripts/build-icons.py` (usa o `icons.svg` versionado). O build gera também `static/public/static/altcha.umd.js`, que precisa seguir para o próximo estágio.
  - `backend` (`golang:1.27.3-alpine`): `go mod download` antes de copiar o código (cache de camada); `go install github.com/knadh/stuffbin/stuffbin@v1.3.0`; copia o repositório e, do estágio anterior, `static/admin/dist` e `static/public/static/altcha.umd.js`; compila com `CGO_ENABLED=0 go build -o listmonk -ldflags="-s -w -X 'main.buildString=${LISTMONK_VERSION} (local)' -X 'main.versionString=${LISTMONK_VERSION}'" ./cmd`; empacota com `stuffbin -a stuff -in listmonk -out listmonk` e exatamente a lista `STATIC` do `Makefile` (linhas 40 a 48).
  - `runtime` (`alpine:3.22`): `apk add --no-cache ca-certificates tzdata shadow su-exec`; cria grupo e usuário `app` com UID/GID 1000; `WORKDIR /listmonk`; copia binário, `config.toml.sample` como `config.toml` e `docker-entrypoint.sh`; cria `/listmonk/uploads`; `chown -R 1000:1000 /listmonk`; `EXPOSE 9000`; `ENTRYPOINT ["docker-entrypoint.sh"]`; `CMD ["./listmonk"]`.

- [ ] **Passo 4: rodar o teste do passo 1.** Esperado: PASS; a saída contém `v7.0.0-local`.

- [ ] **Passo 5: conferir os assets embutidos.** Run: `docker run --rm --entrypoint sh listmonk-local:test -c 'ls /listmonk; id app'`
  Esperado: `listmonk config.toml uploads` e `uid=1000(app) gid=1000(app)`. Os assets são verificados de fato na Tarefa 2, passo 4 (página de login com CSS carregado).

- [ ] **Passo 6: checkpoint.**

### Tarefa 2: compose base (app e db) com segredos

**Arquivos:**
- Criar: `docker-compose.prod.yml`
- Criar: `deploy/.env.example`
- Criar: `deploy/secrets/.gitkeep`
- Modificar: `.gitignore` (acrescentar `deploy/.env`, `deploy/secrets/*`, `!deploy/secrets/.gitkeep`, `backups/`)

**Interfaces:**
- Consome: imagem da Tarefa 1.
- Produz: rede `internal`; serviços `app` (alcançável em `http://app:9000` na rede) e `db` (`db:5432`, banco, usuário e nome `listmonk`); segredos `db_password`, `admin_password`, `ts_authkey` lidos de `deploy/secrets/<nome>`; volumes `listmonk-db`, `listmonk-uploads`; variáveis de `deploy/.env`: `LISTMONK_VERSION`, `LISTMONK_ADMIN_USER`, `TZ`, `TS_HOSTNAME`, `BACKUP_HOST_DIR`, `BACKUP_HOUR`.

- [ ] **Passo 1: teste que falha.** Run: `cp deploy/.env.example deploy/.env; $DC up -d --build app db && sleep 20 && curl -fsS http://127.0.0.1:9000/health`
  Esperado agora: FAIL.

- [ ] **Passo 2: escrever `deploy/.env.example`.** Valores: `LISTMONK_VERSION=v7.0.0-local`, `LISTMONK_ADMIN_USER=admin`, `TZ=America/Sao_Paulo`, `TS_HOSTNAME=listmonk`, `BACKUP_HOST_DIR=/mnt/c/Users/<usuario>/Backups/listmonk`, `BACKUP_HOUR=3`. Cada linha com um comentário curto em português.

- [ ] **Passo 3: escrever `docker-compose.prod.yml` com `app` e `db`.**
  - `db`: `postgres:17-alpine`; `POSTGRES_USER=listmonk`, `POSTGRES_DB=listmonk`, `POSTGRES_PASSWORD_FILE=/run/secrets/db_password`; healthcheck `pg_isready -U listmonk -d listmonk`; volume `listmonk-db:/var/lib/postgresql/data`; sem `ports`; `restart: unless-stopped`.
  - `app`: `build: {context: ., dockerfile: deploy/Dockerfile, args: {LISTMONK_VERSION: ${LISTMONK_VERSION}}}`, `image: listmonk-local:${LISTMONK_VERSION}`; `user: "1000:1000"` com `PUID=1000` e `PGID=1000` (com UID não root, o entrypoint cai no ramo `exec "$@"` e o sinal chega ao processo); `init: true`; `command: [sh, -c, "./listmonk --install --idempotent --yes --config '' && ./listmonk --upgrade --yes --config '' && exec ./listmonk --config ''"]`; variáveis `LISTMONK_app__address=0.0.0.0:9000`, `LISTMONK_db__host=db`, `LISTMONK_db__port=5432`, `LISTMONK_db__user=listmonk`, `LISTMONK_db__database=listmonk`, `LISTMONK_db__ssl_mode=disable`, `LISTMONK_db__password_FILE=/run/secrets/db_password`, `LISTMONK_ADMIN_USER=${LISTMONK_ADMIN_USER}`, `LISTMONK_ADMIN_PASSWORD_FILE=/run/secrets/admin_password`, `TZ=${TZ}`; `depends_on: db: condition: service_healthy`; healthcheck `wget -qO- http://127.0.0.1:9000/health`; `ports: ["127.0.0.1:9000:9000"]`; volume `listmonk-uploads:/listmonk/uploads`; `stop_grace_period: 30s`; `restart: unless-stopped`.
  - Bloco `secrets:` de nível superior com `file: ./deploy/secrets/<nome>` para os três segredos.

- [ ] **Passo 4: gerar segredos e rodar o teste do passo 1.** Run: `for s in db_password admin_password; do openssl rand -base64 24 > deploy/secrets/$s; done; echo placeholder > deploy/secrets/ts_authkey`, depois o comando do passo 1.
  Esperado: PASS, `{"data":true}`. Em seguida `curl -fsS http://127.0.0.1:9000/admin/login | grep -c 'admin/static/style.css'` retorna `1` ou mais, e `curl -fsS -o /dev/null -w '%{http_code}' http://127.0.0.1:9000/admin/static/style.css` retorna `200` (assets embutidos).

- [ ] **Passo 5: checar o isolamento.** Run: `$DC exec app id -u; $DC port db 5432 || echo sem-porta`
  Esperado: `1000` e `sem-porta`.

- [ ] **Passo 6: reinício preserva dados (foco 3).** Run: `$DC exec db psql -U listmonk -tAc "select count(*) from users"` (anotar N), depois `$DC restart app && sleep 15`, repetir a contagem.
  Esperado: mesmo N (pelo menos 1), e `$DC logs app` sem `DROP` nem reinstalação.

- [ ] **Passo 7: parada limpa e segredo ausente (foco 5).** Run: `time $DC stop app; $DC ps -a app --format '{{.ExitCode}}'`
  Esperado: menos de 10 s e código diferente de `137`. Depois `mv deploy/secrets/db_password /tmp/dbp; $DC up -d app db; echo $?; mv /tmp/dbp deploy/secrets/db_password`
  Esperado: código diferente de 0 e mensagem citando o arquivo de segredo ausente.

- [ ] **Passo 8: checkpoint.**

### Tarefa 3: Caddy e Tailscale Funnel

**Arquivos:**
- Criar: `deploy/Caddyfile`
- Criar: `deploy/tailscale-serve.json`
- Modificar: `docker-compose.prod.yml` (serviços `tailscale` e `caddy`, volume `tailscale-state`)

**Interfaces:**
- Consome: `app:9000` e o segredo `ts_authkey` da Tarefa 2.
- Produz: Caddy ouvindo em `127.0.0.1:8080` dentro do namespace de rede do serviço `tailscale`; Funnel público `https://${TS_HOSTNAME}.<tailnet>.ts.net` encaminhando para esse Caddy.

- [ ] **Passo 1: teste que falha (allowlist, foco 2).** Criar o script `deploy/tests/allowlist.sh`, que roda `wget -S -qO- http://127.0.0.1:8080<rota>` via `$DC exec tailscale` e compara o status com o esperado:
  - 404: `/admin`, `/admin/`, `/admin/login`, `/ADMIN`, `/api/settings`, `/api/subscribers`, `/api/public/../settings`, `/subscription/../admin`, `/api/mcp`
  - 200: `/health`, `/robots.txt`, `/`, `/subscription/form`, `/api/public/lists`, `/archive` (ou 404 do próprio listmonk, se o arquivo público estiver desligado; aceitar qualquer status vindo do app desde que não seja o 404 do Caddy, identificado pelo cabeçalho `X-Blocked: 1`)

  O script sai com código 1 na primeira divergência. Run: `sh deploy/tests/allowlist.sh`. Esperado agora: FAIL.

- [ ] **Passo 2: escrever `deploy/Caddyfile`.** `auto_https off`; site `:8080`; um matcher nomeado `@public` com `path /subscription/* /link/* /campaign/* /archive /archive/* /archive.xml /api/public/* /public/* /uploads/* /health /robots.txt /`; `handle @public { reverse_proxy app:9000 }`; `handle { header X-Blocked 1; respond 404 }`. O Caddy normaliza o caminho antes do matcher; o teste do passo 1 é a prova.

- [ ] **Passo 3: escrever `deploy/tailscale-serve.json`.** `TCP` 443 com `HTTPS: true`; `Web` em `${TS_CERT_DOMAIN}:443` com handler `/` e `Proxy` `http://127.0.0.1:8080`; `AllowFunnel` `${TS_CERT_DOMAIN}:443: true`.

- [ ] **Passo 4: acrescentar os serviços ao compose.**
  - `tailscale`: `tailscale/tailscale` (tag fixada), `hostname: ${TS_HOSTNAME}`, `TS_HOSTNAME=${TS_HOSTNAME}`, `TS_AUTHKEY=file:/run/secrets/ts_authkey`, `TS_STATE_DIR=/var/lib/tailscale`, `TS_USERSPACE=true`, `TS_SERVE_CONFIG=/config/serve.json`, `TS_EXTRA_ARGS=--advertise-tags=tag:listmonk`; volumes `tailscale-state:/var/lib/tailscale` e `./deploy/tailscale-serve.json:/config/serve.json:ro`; rede `internal`; segredo `ts_authkey`; `restart: unless-stopped`.
  - `caddy`: `caddy:2.10-alpine`, `network_mode: service:tailscale`, volume `./deploy/Caddyfile:/etc/caddy/Caddyfile:ro`, `depends_on: [tailscale, app]`, `restart: unless-stopped`.

- [ ] **Passo 5: rodar o teste da allowlist sem Funnel.** Com `ts_authkey` ainda placeholder, o tailscale não autentica, mas o namespace de rede existe. Run: `$DC up -d && sleep 10 && sh deploy/tests/allowlist.sh`
  Esperado: PASS.

- [ ] **Passo 6: Funnel real (exige ação do usuário).** O usuário habilita HTTPS e o nodeAttr `funnel` na política da tailnet, cria a tag `tag:listmonk` e gera uma auth key reutilizável, não efêmera, com essa tag, e grava a chave em `deploy/secrets/ts_authkey`. Run: `$DC up -d --force-recreate tailscale caddy && sleep 20 && $DC exec tailscale tailscale funnel status`
  Esperado: `https://listmonk.<tailnet>.ts.net` com `Funnel on`. De fora da tailnet (dados móveis do celular), abrir `/health` (`{"data":true}`) e `/admin` (404).

- [ ] **Passo 7: checkpoint.**

### Tarefa 4: backup automático

**Arquivos:**
- Criar: `deploy/backup/backup.sh`
- Modificar: `docker-compose.prod.yml` (serviço `backup`)

**Interfaces:**
- Consome: `db:5432` e o segredo `db_password`; `BACKUP_HOST_DIR` e `BACKUP_HOUR` de `deploy/.env`.
- Produz: `backup.sh` com modos `loop` (padrão: dorme até `BACKUP_HOUR`:00 e roda; repete diariamente) e `once`; dumps `-Fc` em `/backups/daily/listmonk-AAAAMMDD-HHMM.dump`, cópia aos domingos em `/backups/weekly/`; retenção de 7 diários e 4 semanais; espelho de `/backups` em `/offsite`.

- [ ] **Passo 1: teste que falha.** Run: `$DC run --rm backup once && ls backups/daily/*.dump && ls "$BACKUP_HOST_DIR"/daily/*.dump` (com `BACKUP_HOST_DIR` carregado de `deploy/.env`)
  Esperado agora: FAIL.

- [ ] **Passo 2: escrever `deploy/backup/backup.sh` (POSIX sh, `set -eu`).** `PGPASSWORD` lido de `/run/secrets/db_password`; `pg_dump -h db -U listmonk -d listmonk -Fc` grava primeiro em arquivo `.tmp` e renomeia no fim (dump parcial nunca parece válido); poda por ordenação de nome; a cópia para `/offsite` (`cp -r` dos arquivos novos e remoção dos podados) fica num bloco cuja falha só registra `ERRO offsite: <motivo>` no log e não encerra o script. Cada execução registra uma linha com data, arquivo e tamanho.

- [ ] **Passo 3: acrescentar o serviço `backup`.** Imagem `postgres:17-alpine`; `entrypoint: ["sh", "/backup.sh"]`; `command: ["loop"]`; volumes `./deploy/backup/backup.sh:/backup.sh:ro`, `./backups:/backups`, `${BACKUP_HOST_DIR}:/offsite`; segredo `db_password`; `TZ=${TZ}`, `BACKUP_HOUR=${BACKUP_HOUR}`; `depends_on: db: condition: service_healthy`; `restart: unless-stopped`. Criar `BACKUP_HOST_DIR` antes (`mkdir -p`).

- [ ] **Passo 4: rodar o teste do passo 1, depois a falha do offsite (foco 4).** Esperado: PASS. Depois `$DC run --rm -v /nao/existe/ro:/offsite:ro backup once; echo $?`
  Esperado: código 0, novo dump em `backups/daily/` e linha `ERRO offsite` na saída.

- [ ] **Passo 5: restauração.** Run: `$DC exec db createdb -U listmonk restore_test && $DC exec -T db pg_restore -U listmonk -d restore_test < "$(ls -t backups/daily/*.dump | head -1)" && $DC exec db psql -U listmonk -d restore_test -tAc "select count(*) from users" && $DC exec db dropdb -U listmonk restore_test`
  Esperado: a mesma contagem da Tarefa 2, passo 6.

- [ ] **Passo 6: checkpoint.**

### Tarefa 5: manual de operação

**Arquivos:**
- Criar: `deploy/README.md`
- Criar: `deploy/exemplo-importacao.csv`

**Interfaces:**
- Consome: nomes de serviços, variáveis, segredos e scripts das Tarefas 1 a 4.

- [ ] **Passo 1: teste que falha.** Run: `$DC exec db psql -U listmonk -tAc "select key, value from settings where key in ('app.root_url','security.signed_links','app.concurrency','app.message_rate','app.message_sliding_window','app.message_sliding_window_duration','app.message_sliding_window_rate','privacy.unsubscribe_header') order by key"`
  Esperado agora: FAIL (valores padrão).

- [ ] **Passo 2: escrever `deploy/README.md` em português.** Seções: pré-requisitos (WSL2, Docker no Ubuntu, conta Tailscale, senha de app do Gmail com verificação em duas etapas); primeira instalação (copiar `.env`, gerar os três segredos, preparar a tailnet como na Tarefa 3, passo 6, `$DC up -d --build`); checklist pós-instalação com os valores exatos da seção 10 do spec (`root_url` = endereço do Funnel, definido uma única vez; SMTP `smtp.gmail.com`, 587, `STARTTLS`, auth `login`, `max_conns` 1; concorrência 1, taxa 1, janela deslizante 24h com 250; `security.signed_links` `{"enabled": true, "ttl": "0"}`; `from_email` igual à conta Gmail; `unsubscribe_header` ligado; TOTP no admin); importação do CSV (lista privada, opt-in simples, status `confirmed`, só com consentimento prévio); manter a WSL ativa (`[wsl2] vmIdleTimeout=-1` em `%UserProfile%\.wslconfig` e tarefa no Agendador do Windows que roda `wsl -d Ubuntu -e true` no logon); atualização (backup `once`, `$DC up -d --build`); restauração (Tarefa 4, passo 5); limitações conhecidas (links de senha e notificação do admin abertos trocando o host por `localhost:9000`; campanhas só avançam com a máquina ligada; cota diária do Gmail inclui testes e confirmações).

- [ ] **Passo 3: escrever `deploy/exemplo-importacao.csv`.** Cabeçalho `email,name,attributes` e duas linhas fictícias com domínio `example.com`.

- [ ] **Passo 4: o usuário aplica o checklist pelo painel em `http://localhost:9000/admin/settings`; rodar o teste do passo 1.** Esperado: `app.root_url` com o endereço `ts.net`, `security.signed_links` com `"ttl": "0"`, `app.message_sliding_window_rate` `250`, `app.message_sliding_window_duration` `"24h"`, concorrência e taxa `1`.

- [ ] **Passo 5: checkpoint.**

### Tarefa 6: CLAUDE.md

**Arquivos:**
- Criar: `CLAUDE.md`
- Criar, se o `CLAUDE.md` passar de cerca de 250 linhas: `.claude/rules/backend-go.md`, `.claude/rules/frontend-admin.md`, `.claude/rules/deploy.md`

**Interfaces:**
- Consome: caminhos e comandos reais do repositório e das Tarefas 1 a 5.

- [ ] **Passo 1: teste que falha.** Criar `deploy/tests/claude-md.ps1`, que falha se `CLAUDE.md` não existir; se contiver o caractere `—`; se algum caminho entre crases do tipo `pasta/arquivo` não existir no disco; ou se faltar algum destes títulos de seção: `Visão geral`, `Mapa do repositório`, `Fluxo de dados`, `Comandos`, `Regras obrigatórias`, `Diretrizes de evolução`, `Produção`. Run: `pwsh -File deploy/tests/claude-md.ps1`. Esperado agora: FAIL.

- [ ] **Passo 2: escrever `CLAUDE.md` conforme a seção 12 do spec.** Regras imperativas e verificáveis, ancoradas no código:
  - Handlers ficam em `cmd/` como métodos de `*App`, finos, e delegam a `internal/core`.
  - `core` devolve `echo.HTTPError` com mensagem i18n.
  - SQL só em `queries/*.sql`, com parâmetros, registrado em `models/queries.go`. Consultas arbitrárias de assinantes passam por transação somente leitura e por `sanitizeSQLExp`.
  - Rota nova sempre com `auth.Perm` ou `HasListPerm`; permissão nova também em `permissions.json`.
  - Mudança de schema: alterar `schema.sql` e criar a migração em `internal/migrations/vX.Y.Z.go`, registrada em `cmd/upgrade.go`, idempotente.
  - Strings visíveis passam por `i18n/en.json`.
  - Interfaces pequenas no consumidor, como `manager.Store` e `manager.Messenger`; nova forma de envio é um novo `Messenger`, sem editar o manager.
  - Estilo: early return, funções curtas, ternário onde Go permitir (Go não tem ternário: usar atribuição com `if` de uma linha), sem abstração especulativa.
  - Testes: `go test ./...` e Playwright em `tests/`.
  - Segredos só por `LISTMONK_*_FILE`.

  Diretrizes de evolução, marcadas como não aplicar agora: git e CI/CD com GitHub Actions, registry, `golangci-lint`, testes de contrato com `docs/swagger`, cache distribuído, filas, CQRS, Event Sourcing, Saga, microsserviços, canary e blue-green. Para cada uma, o gatilho que a justificaria.

- [ ] **Passo 3: rodar o teste.** Esperado: PASS.

- [ ] **Passo 4: checkpoint.**

### Tarefa 7: verificação ponta a ponta

**Arquivos:** nenhum novo.

- [ ] **Passo 1: stack saudável.** Run: `$DC ps --format '{{.Service}} {{.Health}} {{.State}}'`. Esperado: `app` e `db` `healthy`; `caddy`, `tailscale` e `backup` `running`.

- [ ] **Passo 2: allowlist de novo.** Run: `sh deploy/tests/allowlist.sh`. Esperado: PASS.

- [ ] **Passo 3: campanha de teste.** O usuário cria uma lista privada com 2 ou 3 endereços próprios e envia uma campanha. Esperado: os e-mails chegam; pelo celular fora da tailnet, os links de visualização, preferências e descadastro abrem pelo endereço `ts.net`, e o descadastro muda o status da assinatura no painel.

- [ ] **Passo 4: retomada após reinício (foco 1).** Ajustar temporariamente a janela para `1` mensagem a cada `1m`, iniciar uma campanha para os 3 endereços, rodar `$DC restart app` depois do primeiro envio e esperar 4 minutos. Esperado: exatamente 3 e-mails no total (nenhum duplicado) e a campanha `finished`. Depois, restaurar a janela para `24h` e `250` e rodar de novo o teste da Tarefa 5, passo 1.

- [ ] **Passo 5: informar ao usuário** o que passou, o que ficou dependendo de ação manual dele e os caminhos dos arquivos criados.
