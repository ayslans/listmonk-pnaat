---
paths:
  - "deploy/**"
  - "docker-compose.prod.yml"
  - ".dockerignore"
  - ".gitignore"
---

# Produção (Docker na WSL)

Complementa `CLAUDE.md` e `deploy/README.md` (manual do operador, em português). Vale para `deploy/` e `docker-compose.prod.yml`.

## Topologia

| Serviço | Papel | Exposição |
|---|---|---|
| app | Imagem própria de `deploy/Dockerfile`, usuário 1000, `init: true` | Só `127.0.0.1:${APP_HOST_PORT}` (padrão 9000) |
| db | postgres:17-alpine, volume `listmonk-db` | Nenhuma porta publicada |
| tailscale | Funnel HTTPS com hostname fixo, `deploy/tailscale-serve.json`. Modo kernel (`TS_USERSPACE: "false"`, `NET_ADMIN`, `/dev/net/tun`): em userspace o Funnel não recebia conexões; não volte | Internet, só para o Caddy |
| caddy | Allowlist de rotas públicas em `deploy/Caddyfile`, rede `internal`, porta 8080, `admin off`; o tailscale o alcança em `http://caddy:8080` | Interna, sem porta publicada |
| backup | `deploy/backup/backup.sh` em laço diário, dump `pg_dump -Fc` | Bind `./backups` e pasta do Windows |

Nesta máquina `APP_HOST_PORT` é 9100 (ver `deploy/README.md`), porque o ambiente de dev (`dev/docker-compose.yml`) publica `127.0.0.1:9000`; só suba o dev com a 9000 livre.

Atalho: `DC="docker compose -f docker-compose.prod.yml --env-file deploy/.env"`, sempre na raiz, dentro da WSL.

## Regras obrigatórias

- Nunca publique porta além de `127.0.0.1:${APP_HOST_PORT}`. Nunca publique a porta do Postgres.
- O Funnel só alcança o que está no `@public` de `deploy/Caddyfile`. Toda alteração no Caddyfile exige rodar `sh deploy/tests/allowlist.sh` com a stack no ar; variações como `/ADMIN`, `/api/settings` e `/api/public/../settings` devem continuar em 404.
- Nunca use `latest`. Versões fixas: golang:1.27.3-alpine, oven/bun:1.4.3, alpine:3.22, postgres:17-alpine, caddy:2.10-alpine, tailscale/tailscale:v1.90.9. Atualizar versão é mudança deliberada, com backup antes.
- `LISTMONK_VERSION` vem de `deploy/.env` e define a tag `listmonk-local:<versão>`. Sem sufixo `-beta`, `-rc` ou `nightly`.
- Segredo só em `deploy/secrets` (um arquivo por segredo, ignorado pelo `.gitignore`), entregue como Docker secret e lido por `LISTMONK_*_FILE` ou `*_FILE`. Nunca em `deploy/.env`, no compose, em log ou em relatório.
- Falha rápida é intencional: segredo ausente impede a subida, e `TZ`, `BACKUP_HOST_DIR`, `TS_HOSTNAME` e `LISTMONK_ADMIN_USER` usam `${VAR:?mensagem}`. Toda variável obrigatória nova no compose usa a mesma forma. Não troque por valor padrão.
- Comando do app: `--install --idempotent --yes`, depois `--upgrade --yes`, depois `exec ./listmonk`, todos com `--config ''`. Não remova o `--idempotent` nem o `exec` (sem ele o SIGTERM não chega e a campanha morre por SIGKILL).
- Suba com `$DC up -d --no-build`. Build (`$DC build app`) só com memória livre: o vite do editor estoura a WSL de 5 GB. Se o build terminar com "killed", pare outras stacks e repita.
- Não altere `Dockerfile`, `docker-compose.yml`, `docker-entrypoint.sh`, `.dockerignore` nem `.goreleaser.yml` da raiz: são do release do upstream.
- Diretório estático novo embutido pelo stuffbin entra nas duas listas: `STATIC` do `Makefile` e o passo stuffbin de `deploy/Dockerfile`. Pasta nova de código Go entra também nos `COPY` do estágio backend.
- `deploy/Dockerfile` copia pasta por pasta. Nunca use `COPY . .`: o builder clássico ignora `deploy/Dockerfile.dockerignore` e levaria `deploy/secrets` para a imagem.

- Twelve-Factor aplicado: config por env e secrets, logs no stdout (`$DC logs`), estado só no Postgres e nos volumes nomeados, processos descartáveis com `restart: unless-stopped` e healthcheck. Não grave estado no sistema de arquivos do container fora de `/listmonk/uploads`.
- Zero Trust e menor privilégio: o admin exige login mesmo em localhost, com TOTP ativo na conta de administrador; o app roda como usuário 1000, nunca root; cada serviço recebe só os secrets que usa no compose.
- Documentação como código: mudança de operação atualiza `deploy/README.md` no mesmo trabalho e passa em `deploy/tests/readme.ps1`.

## Configuração da aplicação

- Envio, `root_url`, upload e privacidade ficam na tabela `settings` (painel ou `/api/settings`), não no TOML. `PUT /api/settings` exige o objeto completo; para uma chave, use `PUT /api/settings/:key`. Com campanha em andamento, a mudança fica pendente (`needs_restart`) até o reinício manual.
- Cota do Gmail: `app.concurrency` 1, `app.message_rate` 1, `app.message_sliding_window` true, duração `24h`, taxa `250`; SMTP `smtp.gmail.com:587`, STARTTLS, `max_conns` 1. Não aumente sem pedido do usuário: a conta pode ser bloqueada.
- Testes de envio, opt-ins e notificações contam na cota diária e não passam pela janela. Prefira dois ou três endereços próprios para testes.
- A janela deslizante é fixa, ancorada no início do app e em memória (`internal/manager/manager.go`, `internal/manager/pipe.go`): reiniciar o app zera o contador, e o pior caso são 2x250 em 24h. Divida a lista em campanhas de no máximo 225 destinatários, em dias diferentes, e não reinicie o app durante um envio. O teste de reinício no meio da campanha só vale numa lista de 2 ou 3 endereços.
- Desligue `app.enable_public_subscription_page` (todas as listas são privadas).
- `app.root_url` é o endereço do Funnel, definido uma vez. Mudá-lo quebra os links já enviados.
- `security.signed_links` fica `{"enabled": true, "ttl": "0"}`.

## Backup e restauração

- Antes de upgrade, migração ou restauração: `$DC exec backup sh /backup.sh once` e confira `$DC logs --tail 5 backup`.
- Retenção: 7 diários e 4 semanais em `./backups`, espelhados na pasta do Windows (`BACKUP_HOST_DIR`). O espelho só roda se a pasta tiver o sentinela `.listmonk-offsite`; falha na cópia aparece como `ERRO offsite` sem derrubar o serviço.
- O `loop` faz backup imediato se o último dump local tiver mais de 24h (PC desligado na hora). Confira semanalmente `ls -lt backups/daily` e `$DC logs backup | grep ERRO`.
- O dump contém a senha de app do Gmail. Trate `./backups` e a pasta do Windows como sensíveis.
- Restauração: siga a seção "Restauração" de `deploy/README.md`. Teste primeiro num banco temporário.

## Testes de deploy

- `pwsh -File deploy/tests/readme.ps1`: termos obrigatórios e ausência de travessão no `deploy/README.md`.
- `pwsh -File deploy/tests/claude-md.ps1`: seções, caminhos citados e ausência de travessão no `CLAUDE.md` e em `.claude/rules`.
- `sh deploy/tests/allowlist.sh`: rotas bloqueadas e liberadas pelo Caddy (stack no ar).
- Mudou `deploy/README.md`, `CLAUDE.md` ou o Caddyfile: rode o teste correspondente e relate o resultado.
- Documentação em português, sem travessão.
