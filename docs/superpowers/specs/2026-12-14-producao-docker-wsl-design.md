# Design: listmonk em produção com Docker na WSL, e CLAUDE.md do repositório

Data: 2026-12-14
Status: revisado por construtor independente; aguardando aprovação

## 1. Intenção

Operar o listmonk (cópia local deste repositório, sem git) em produção para uma lista real de cerca de 450 destinatários externos, rodando inteiramente em containers Docker dentro da WSL de uma máquina Windows pessoal. Em paralelo, consolidar num `CLAUDE.md` na raiz as regras de arquitetura, engenharia e operação calibradas para este código, para que assistentes de código trabalhem nele com segurança.

O motivo de compilar a imagem a partir deste código (e não usar a imagem oficial) é controlar exatamente o que roda e manter aberta a possibilidade de corrigir ou estender o sistema. O mantenedor original deixou de aceitar contribuições em novembro de 2026, então qualquer ajuste futuro será local.

## 2. Objetivos

1. `docker compose up -d` numa WSL limpa sobe o sistema completo, compilado a partir desta pasta, sem exigir Go, Bun, Python, make ou bash no Windows.
2. Destinatários externos conseguem usar todos os links dos e-mails (descadastro, preferências, opt-in, rastreamento, arquivo público) por um endereço HTTPS fixo.
3. O painel `/admin` não fica exposto à internet.
4. Os envios respeitam a cota do Gmail pessoal sem interrupção no meio da campanha.
5. Nenhum segredo fica em arquivo versionável ou em texto puro no compose.
6. Backup diário do Postgres com cópia fora da WSL e procedimento de restauração testado.
7. `CLAUDE.md` denso e acionável, ancorado em caminhos e comandos reais.

## 3. Não objetivos

- Alta disponibilidade, múltiplas instâncias, Kubernetes ou Swarm. O listmonk controla campanhas num único processo; escalar horizontalmente não se aplica.
- Integração com a Gmail API (descartada: mesmo limite que o SMTP e token OAuth expirando a cada 7 dias em app não verificado).
- Pipeline de CI/CD, registry e GitOps. Ficam como diretriz de evolução no `CLAUDE.md`, pois a pasta ainda não está sob git.
- Processamento de bounces (o Gmail pessoal não oferece webhook; POP3 de bounce fica fora).
- Alterações no código Go ou no frontend da aplicação.

## 4. Antiobjetivos (falhas mesmo que "funcione")

- Links de descadastro quebrados em e-mails já enviados (endereço público mudando).
- Conta Gmail bloqueada no meio de uma campanha por exceder a cota.
- `/admin` ou Postgres alcançáveis pela internet.
- Senhas padrão (`listmonk/listmonk`) em produção.
- Backup existente apenas dentro da mesma WSL.
- `CLAUDE.md` genérico, que imponha DDD, hexagonal, CQRS ou microsserviços a um monólito pragmático.

## 5. Restrições

- Host: Windows 11 com WSL2. Docker Engine dentro da WSL (ou Docker Desktop com backend WSL; o compose deve funcionar nos dois).
- O `Dockerfile` atual da raiz depende de um binário pré-compilado pelo goreleaser e é usado pelo release do mantenedor (`.goreleaser.yml`). Não deve ser alterado; o novo Dockerfile fica em arquivo separado.
- Versões de toolchain: o repositório não é consistente (`.go-version` diz 1.26.1, `go.mod` diz 1.27.3; o email-builder declara `bun@1.3.14`, o `dev/app.Dockerfile` usa 1.4.3). Decisão minha: seguir `go.mod` (Go 1.27.3) e o ambiente de dev (Bun 1.4.3), que é o que o mantenedor efetivamente usa.
- `scripts/build-icons.py` baixa ícones do GitHub em tempo de build, o que torna o build não reproduzível. `static/admin/assets/static/icons.svg` já está no repositório: o Dockerfile usa esse arquivo e não regenera os ícones (dispensa Python na imagem).
- O build oficial é `make dist`: compila o frontend (`static/admin`, com o email-builder em `static/admin/assets/js/email-builder`), gera o sprite de ícones, compila o Go com `CGO_ENABLED=0` e ldflags de versão, e embute os assets com `stuffbin`.
- A pasta não é repositório git e não há arquivo `VERSION`: a versão de build vem de `ARG LISTMONK_VERSION` (o Makefile já aceita a variável).
- `docker-entrypoint.sh` chama `su-exec ... "$@"` sem `exec`, e o comando do compose adiciona um `sh -c`. Sem correção, o SIGTERM do `docker stop` não chega ao listmonk e ele morre por SIGKILL no meio de uma campanha. O compose deve usar `init: true` e `exec` no último comando do `sh -c`; o entrypoint não é alterado.
- Configurações de envio, `root_url`, upload e privacidade ficam na tabela `settings` do banco e são editadas pelo painel ou pela API `/api/settings`, não pelo `config.toml`.
- Gmail pessoal: cerca de 500 destinatários por dia, contando e-mails de teste, confirmações de opt-in e notificações. SMTP `smtp.gmail.com:587`, STARTTLS, auth `login`, senha de app (exige verificação em duas etapas na conta).
- A máquina pode estar desligada; campanhas agendadas só disparam quando a WSL e os containers estiverem ativos.

## 6. Abordagens consideradas

| Abordagem | Troca | Decisão |
|---|---|---|
| 1. Imagem oficial `listmonk/listmonk` com versão fixada e compose reforçado | Mais simples; o código desta pasta não entra em produção e customizações exigem migrar depois | Descartada |
| 2. Imagem própria multi-stage compilada desta pasta, compose de produção e `CLAUDE.md` | Controle total e build reproduzível sem toolchain no Windows; build mais lento e mais arquivos para manter | **Escolhida pelo usuário** |
| 3. Abordagem 2 com CI/CD, registry e GitOps | Mais completa; exige git e registry que ainda não existem | Registrada como evolução |

Decisões derivadas, tomadas na conversa:
- Envio por SMTP do Gmail com senha de app (escolha do usuário), não Gmail API.
- Exposição pública por Tailscale Funnel (proposta minha, não contestada pelo usuário): HTTPS gratuito com endereço fixo `https://<máquina>.<tailnet>.ts.net`, sem domínio próprio e sem abrir portas no roteador. Cloudflare Tunnel gratuito sem domínio foi descartado porque o endereço muda a cada reinício.

## 7. Arquitetura alvo

```
Internet ──HTTPS──> tailscale (Funnel :443)
                        │
                        v
                 caddy (rede interna) ── allowlist de rotas públicas
                        │
                        v
 localhost:9000 ──> app (listmonk, imagem própria, não root)
 (só no host)           │
                        v
                   db (postgres:17-alpine, volume nomeado, sem porta publicada)
                        ^
                        │
                   backup (pg_dump diário, rotação, cópia para pasta no Windows)
```

Serviços do `docker-compose.prod.yml` (nome sugerido) na raiz:

1. **app**: build de `deploy/Dockerfile`. Porta publicada apenas em `127.0.0.1:9000` (acesso ao `/admin` pelo navegador do Windows). Comando de inicialização igual ao compose oficial: `--install --idempotent --yes`, depois `--upgrade --yes`, depois execução normal, todos com `--config ''`. Volume para `/listmonk/uploads`. Usa `docker-entrypoint.sh` existente com `PUID/PGID` diferentes de 0. Healthcheck em `/health`. `restart: unless-stopped`.
2. **db**: `postgres:17-alpine`, sem porta publicada, credenciais via Docker secrets (`POSTGRES_PASSWORD_FILE`), healthcheck `pg_isready`, volume nomeado.
3. **caddy**: proxy reverso interno. Encaminha ao app apenas as rotas públicas e responde 404 para o resto (em especial `/admin*` e `/api/*` não públicas). Rotas permitidas: `/subscription/*`, `/link/*`, `/campaign/*`, `/archive*`, `/api/public/*`, `/public/*`, `/uploads/*`, `/health`, `/robots.txt`, `/`. Sem TLS próprio (o Funnel termina o TLS).
4. **tailscale**: imagem oficial `tailscale/tailscale`, autenticada por auth key em Docker secret, estado em volume nomeado, Funnel apontando para o caddy. `TS_SERVE_CONFIG` versionado em `deploy/`.
5. **backup**: container leve com cliente Postgres executando `pg_dump -Fc` diário, retenção local de 7 diários e 4 semanais, e cópia para um bind mount numa pasta do Windows (`/mnt/c/...`), idealmente dentro de uma pasta sincronizada com nuvem (OneDrive ou Google Drive) do usuário.

Redes: uma rede interna para app, db, caddy, tailscale e backup. Apenas `127.0.0.1:9000` publicada no host.

## 8. Imagem própria (`deploy/Dockerfile`)

Multi-stage:
1. **frontend**: `oven/bun:1.4.3`; instala dependências com `--frozen-lockfile` no email-builder e em `static/admin`, compila o email-builder (`bun --bun run build`) e depois o admin (`bun run build`). Usa o `icons.svg` versionado.
2. **backend**: `golang:1.27.3`; `go mod download` com cache, compila `./cmd` com `CGO_ENABLED=0` e ldflags `main.buildString` e `main.versionString` a partir de `ARG LISTMONK_VERSION`; instala `stuffbin` e embute os assets com a mesma lista `STATIC` do Makefile.
3. **runtime**: Alpine fixado por versão (não `latest`), `ca-certificates tzdata shadow su-exec`, copia o binário empacotado, `config.toml.sample` e `docker-entrypoint.sh`. `EXPOSE 9000`.

Um `.dockerignore` deve excluir `node_modules`, `dist`, `tests`, `docs`, backups e segredos.

## 9. Segredos e configuração

- Diretório `deploy/secrets/` (no `.gitignore` e no `.dockerignore`) com um arquivo por segredo: senha do Postgres, senha do admin inicial, auth key do Tailscale.
- App recebe segredos via `LISTMONK_*_FILE`, já suportado por `docker-entrypoint.sh`.
- Variáveis não secretas em `deploy/.env.example` (copiado para `.env`).
- A senha de app do Gmail é inserida pelo painel (Settings > SMTP) e fica na tabela `settings`; o backup do banco, portanto, contém essa senha e deve ser tratado como sensível.

## 10. Configuração pós-instalação (checklist operacional)

Documentada em `deploy/README.md` (em português):
- `app.root_url` = endereço do Funnel.
- SMTP: `smtp.gmail.com`, porta 587, `STARTTLS`, auth `login`, usuário = endereço Gmail, senha de app; `max_conns` 1.
- Limite de envio: `app.concurrency` 1, `app.message_rate` 1, `app.message_sliding_window` true, `app.message_sliding_window_duration` `24h`, `app.message_sliding_window_rate` `250` (decisão do usuário). Uma campanha para 450 destinatários leva dois dias: o listmonk pausa ao atingir 250 e retoma sozinho quando a janela libera, desde que a máquina esteja ligada. Opt-ins e notificações não passam pela janela, mas contam na cota do Gmail.
- Remetente: `app.from_email` (array JSON) com a conta Gmail autenticada.
- Upload: `upload.provider` `filesystem`; `upload.filesystem` é um objeto `{upload_path, upload_uri}` com padrão `uploads` (relativo ao WORKDIR, resolve para `/listmonk/uploads`) e `/uploads`.
- Links assinados: `security.signed_links` = `{"enabled": true, "ttl": "0"}` (decisão do usuário: assinatura mantida, sem expiração), ajustado antes do primeiro envio.
- Endereço público: o usuário já tem conta Tailscale. Hostname fixo `listmonk` (decisão minha), resultando em `https://listmonk.<tailnet>.ts.net`. Antes de subir: habilitar HTTPS e o atributo `funnel` na política da tailnet e gerar uma auth key reutilizável, não efêmera, com tag `tag:listmonk`. O `root_url` é definido uma vez e nunca mais alterado.
- Importação: planilha CSV (decisão do usuário) pelo importador nativo (`/admin/subscribers/import`). Colunas `email`, `name` e `attributes` (JSON opcional). Lista do tipo `private` e `single` opt-in, importação com status de assinatura `confirmed` (decisão minha, assumindo que o consentimento já foi obtido fora do listmonk; caso contrário, as confirmações consumiriam quase dois dias de cota). `deploy/README.md` traz um CSV de exemplo.
- Privacidade: manter `privacy.unsubscribe_header` ativo.
- Segurança: criar admin com senha forte e ativar TOTP.

## 11. Operação

- Subir, parar, atualizar (rebuild da imagem; migrações rodam sozinhas via `--upgrade`), ver logs.
- Manter a WSL ativa: documentar `vmIdleTimeout` em `.wslconfig` e iniciar a distribuição no logon do Windows (Agendador de Tarefas).
- Limitação conhecida: e-mails de recuperação de senha e notificações de campanha ou importação montam links com `root_url`; pelo Funnel esses links de `/admin` retornam 404. O admin deve abri-los trocando o host por `localhost:9000`. Documentar no README.
- Restauração: procedimento `pg_restore` documentado e executado uma vez durante a implementação, como teste.

## 12. CLAUDE.md

Arquivo na raiz, em português, conciso, com seções curtas:
1. Visão do sistema e mapa de diretórios (`cmd/`, `internal/*`, `models/`, `queries/`, `static/`, `i18n/`, `tests/`, `deploy/`).
2. Fluxo de dados: requisição HTTP > middleware de auth e permissão (`internal/auth`) > handler em `cmd/` > `internal/core` > `models.Queries` (SQL em `queries/*.sql`) > Postgres; envio de campanhas pelo `internal/manager` e `internal/messenger`.
3. Comandos exatos: build, testes Go, E2E Playwright, build da imagem, compose.
4. Regras obrigatórias agora, aplicadas à stack real (SOLID, DRY, KISS, YAGNI, Demeter, composição, programação defensiva, validação de entrada, SQL só em `queries/*.sql` com parâmetros, migração nova por versão em `internal/migrations`, permissões via `auth.Perm`, i18n, estilo de código com early return e funções curtas, segredos fora do código, logs).
5. Diretrizes de evolução, explicitamente marcadas como "não aplicar agora": CI/CD e GitOps, registry, linter (`golangci-lint`), testes de contrato com `docs/swagger`, cache distribuído, filas, CQRS, Event Sourcing, Saga, microsserviços, canary e blue-green.
6. Regras de produção: nunca expor `/admin`, nunca usar `latest`, respeitar a cota do Gmail, backup antes de upgrade.

Se ficar longo, regras por área vão para `.claude/rules/`.

## 13. Arquivos previstos

Novos: `deploy/Dockerfile`, `docker-compose.prod.yml`, `deploy/Caddyfile`, `deploy/tailscale-serve.json`, `deploy/backup/` (script e Dockerfile, se necessário), `deploy/.env.example`, `deploy/README.md`, `.dockerignore` (ajustado), `.gitignore` (ajustado), `CLAUDE.md`.
Inalterados: `Dockerfile`, `docker-compose.yml`, `.goreleaser.yml`, todo o código Go e frontend.

## 14. Verificação

- `docker compose -f docker-compose.prod.yml build` conclui na WSL.
- Stack sobe saudável; `/health` responde por `localhost:9000` e pelo endereço do Funnel.
- `/admin` pelo Funnel retorna 404; pelo `localhost:9000`, abre o login.
- Campanha de teste para 2 ou 3 endereços próprios chega, e descadastro, opt-in e rastreamento funcionam pelo endereço público.
- Backup gerado, copiado para a pasta do Windows e restaurado num banco temporário.

## 15. Deixado ao construtor

- Nomes exatos de arquivos e serviços, desde que coerentes com a seção 13.
- Ferramenta de agendamento do backup (cron no container, `supercronic` ou loop com `sleep`).
- Forma de embutir a versão (`ARG` com padrão `v0.0.0-local` ou leitura de `VERSION`).
- Configurar o checklist da seção 10 manualmente pelo painel ou por script usando `/api/settings`.
