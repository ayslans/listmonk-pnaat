<div align="center">

# listmonk PNAAT

Gerenciador de newsletters e listas de e-mail auto-hospedado, baseado no [listmonk](https://listmonk.app), empacotado para rodar em produção com Docker na WSL e publicado na internet com segurança pelo Tailscale Funnel.

![Go](https://img.shields.io/badge/Go-1.27-00ADD8?logo=go&logoColor=white)
![Echo](https://img.shields.io/badge/Echo-v5-00ADD8)
![PostgreSQL](https://img.shields.io/badge/PostgreSQL-17-4169E1?logo=postgresql&logoColor=white)
![Alpine.js](https://img.shields.io/badge/Alpine.js-3-8BC0D0?logo=alpinedotjs&logoColor=white)
![Bun](https://img.shields.io/badge/Bun-1.4-000000?logo=bun&logoColor=white)
![Docker](https://img.shields.io/badge/Docker-Compose-2496ED?logo=docker&logoColor=white)
![Caddy](https://img.shields.io/badge/Caddy-2.10-1F88C0?logo=caddy&logoColor=white)
![Tailscale](https://img.shields.io/badge/Tailscale-Funnel-242424?logo=tailscale&logoColor=white)
![License](https://img.shields.io/badge/licen%C3%A7a-AGPL--3.0-blue)

</div>

## Sumário

- [Visão geral](#visão-geral)
- [Arquitetura](#arquitetura)
- [Stack](#stack)
- [Início rápido](#início-rápido)
- [Principais comandos](#principais-comandos)
- [Configuração](#configuração)
- [Operação](#operação)
- [Boas práticas](#boas-práticas)
- [Estrutura do repositório](#estrutura-do-repositório)
- [Fluxo de contribuição](#fluxo-de-contribuição)
- [Documentação](#documentação)
- [Licença e créditos](#licença-e-créditos)

## Visão geral

Este repositório é uma versão local do listmonk v7 com:

- **Imagem própria** compilada a partir do código (`deploy/Dockerfile`), com marca e logo personalizadas.
- **Stack de produção** em um único `docker-compose.prod.yml`: aplicação, banco, proxy de rotas públicas, túnel HTTPS e backup automático.
- **Exposição mínima**: na internet ficam só as rotas que o assinante usa (descadastro, preferências, rastreamento de links). O painel administrativo fica restrito à máquina local.
- **Envio por SMTP do Gmail**, com limite de envio calibrado para a cota diária da conta.
- **Regras para assistentes de código** em `CLAUDE.md` e `.claude/rules/`.

O projeto original parou de aceitar contribuições em novembro de 2026. Toda manutenção acontece aqui.

## Arquitetura

O listmonk é um **monólito em camadas**: um binário Go, um processo, com o envio de campanhas feito por um worker único em memória. A stack de produção envolve esse binário com serviços de borda e de operação.

```mermaid
flowchart LR
    subgraph Internet
        A[Assinante]
    end
    subgraph WSL["Docker na WSL (rede internal)"]
        T[tailscale<br/>Funnel HTTPS]
        C[caddy<br/>allowlist de rotas]
        L[app<br/>listmonk]
        D[(db<br/>PostgreSQL 17)]
        B[backup<br/>pg_dump diário]
    end
    O[Operador<br/>navegador local]
    G[Gmail SMTP]
    W[(Pasta de backup<br/>no Windows)]

    A -- HTTPS --> T --> C --> L
    O -- 127.0.0.1:APP_HOST_PORT --> L
    L --> D
    L -- STARTTLS 587 --> G
    B --> D
    B --> W
```

**Fluxo de uma requisição na aplicação:** Echo recebe a chamada, os middlewares autenticam (sessão ou token de API) e checam permissões, o handler em `cmd/` valida a entrada e chama `internal/core`, que executa o SQL nomeado de `queries/` no Postgres. O envio de campanhas é feito por `internal/manager`, em lotes, com checkpoint do último assinante para retomar sem reenviar após um reinício.

| Serviço | Papel | Exposição |
|---|---|---|
| `app` | listmonk compilado localmente, usuário sem privilégios | Só `127.0.0.1:${APP_HOST_PORT}` |
| `db` | PostgreSQL 17 com volume nomeado | Nenhuma porta publicada |
| `caddy` | Deixa passar apenas as rotas públicas | Rede interna |
| `tailscale` | Endereço HTTPS fixo na internet, sem abrir portas no roteador | Internet, só para o Caddy |
| `backup` | Dump diário com rotação e cópia para fora da WSL | Pastas locais |

## Stack

| Camada | Tecnologia |
|---|---|
| Backend | Go 1.27, Echo v5, sqlx, goyesql (SQL nomeado), koanf (configuração) |
| Banco | PostgreSQL 17 |
| Painel | Templates Go renderizados no servidor, Alpine.js, Oat, build com Bun |
| Editor visual de e-mail | React e Vite |
| Empacotamento | stuffbin (assets embutidos no binário), Docker multi-stage |
| Borda | Caddy 2.10, Tailscale Funnel |
| Testes | `go test`, Playwright (E2E), scripts de verificação em `deploy/tests/` |

## Início rápido

Pré-requisitos: Windows com WSL2 (Ubuntu), Docker Engine na WSL, conta Tailscale e uma senha de app do Gmail. O passo a passo completo, com a preparação da tailnet, está em [`deploy/README.md`](deploy/README.md).

```sh
# Na WSL, na raiz do projeto
cp deploy/.env.example deploy/.env           # ajuste os valores
mkdir -p deploy/secrets
openssl rand -base64 24 > deploy/secrets/db_password
openssl rand -base64 24 > deploy/secrets/admin_password
# grave a auth key do Tailscale em deploy/secrets/ts_authkey

DC="docker compose -f docker-compose.prod.yml --env-file deploy/.env"
$DC build app            # pesado: faça com memória livre
$DC up -d --no-build
```

Depois, entre no painel em `http://localhost:<APP_HOST_PORT>/admin` e aplique o checklist de configuração do manual.

## Principais comandos

Todos rodam na WSL, na raiz do projeto, com `DC="docker compose -f docker-compose.prod.yml --env-file deploy/.env"`.

| Objetivo | Comando |
|---|---|
| Subir a stack | `$DC up -d --no-build` |
| Ver o estado | `$DC ps` |
| Acompanhar logs | `$DC logs -f --tail 100 app` |
| Recompilar a imagem | `$DC build app && $DC up -d --no-build app` |
| Backup manual | `$DC exec backup sh /backup.sh once` |
| Parar sem perder dados | `$DC stop` |
| Testar a allowlist do Caddy | `sh deploy/tests/allowlist.sh` |
| Status do Funnel | `$DC exec tailscale tailscale funnel status` |

Desenvolvimento e verificação de código (Go roda em container, sem toolchain local):

```sh
GO='docker run --rm -e CGO_ENABLED=0 -v listmonk-gomod:/go/pkg/mod -v "$PWD":/src -w /src golang:1.27.3-alpine'
eval "$GO go test ./..."
eval "$GO go vet ./..."
eval "$GO gofmt -l cmd internal models"
```

Testes de documentação, no PowerShell do Windows:

```powershell
pwsh -File deploy/tests/readme.ps1
pwsh -File deploy/tests/claude-md.ps1
```

## Configuração

A configuração vem de três fontes, nesta ordem:

1. **Variáveis de ambiente** em `deploy/.env` (modelo em `deploy/.env.example`): versão da imagem, porta local, fuso, hostname do Tailscale e backup.
2. **Segredos** em `deploy/secrets/`, um arquivo por segredo, entregues aos containers como Docker secrets e lidos por `LISTMONK_*_FILE`.
3. **Tabela `settings`** no banco, editada pelo painel: endereço público, SMTP, limites de envio, privacidade e segurança.

| Variável | Uso |
|---|---|
| `LISTMONK_VERSION` | Tag da imagem local (`listmonk-local:<versão>`) |
| `APP_HOST_PORT` | Porta do painel em `127.0.0.1` (padrão 9000) |
| `LISTMONK_ADMIN_USER` | Usuário administrador criado na primeira instalação |
| `TZ` | Fuso horário dos containers |
| `TS_HOSTNAME` | Nome da máquina na tailnet, parte do endereço público |
| `BACKUP_HOST_DIR` / `BACKUP_HOUR` | Pasta de cópia externa e hora do backup diário |

## Operação

- **Cota do Gmail:** o envio usa 1 conexão, 1 mensagem por segundo e janela de 250 mensagens em 24 horas. A janela é contada a partir do início do app e zera a cada reinício. Divida listas grandes em campanhas de até 225 destinatários, em dias diferentes.
- **Endereço público:** o `root_url` é gravado em todo link enviado. Defina uma vez e não altere depois do primeiro envio.
- **Backup:** dump diário com 7 cópias diárias e 4 semanais, espelhadas numa pasta do Windows (exige o arquivo sentinela `.listmonk-offsite`). Se o PC estava desligado na hora, o backup roda assim que a stack volta.
- **Disponibilidade:** uma tarefa no Agendador do Windows liga a WSL no logon, e o Docker sobe a stack sozinho.
- **Atualização:** faça backup, recompile a imagem e suba de novo. As migrações de banco rodam automaticamente.

Detalhes, restauração e solução de problemas: [`deploy/README.md`](deploy/README.md).

## Boas práticas

**Segurança**
- Nunca publique o painel, a API privada ou o banco. Rota pública nova entra na allowlist do `deploy/Caddyfile` e no teste `deploy/tests/allowlist.sh`.
- Segredos só em `deploy/secrets/`, nunca em código, `.env`, logs ou commits. Dumps de banco contêm a senha SMTP: trate como sensíveis.
- Mantenha o TOTP ativo na conta administradora e links de assinante sempre assinados.
- Imagens sempre com versão fixa, nunca `latest`.

**Código**
- Handler em `cmd/` é fino; regra de negócio fica em `internal/core`; SQL só em `queries/`, parametrizado.
- Mudança de schema exige alteração em `schema.sql` e migração idempotente em `internal/migrations`.
- Toda string visível passa por i18n. Toda entrada é validada na borda.
- Correção de bug começa por um teste que falha. Antes de concluir, rode `go vet`, `gofmt` e `go test`.

**Operação**
- Backup antes de qualquer atualização ou migração.
- Recompile a imagem só com memória livre: o build do editor visual é pesado.
- Mudança operacional atualiza `deploy/README.md` no mesmo trabalho.

As regras completas para contribuidores e assistentes de código estão em [`CLAUDE.md`](CLAUDE.md).

## Estrutura do repositório

```text
cmd/                    rotas, handlers, inicialização e migrações registradas
internal/               core (regras e dados), manager (envio), auth, messenger, bounce, media
models/  queries/       structs de domínio e SQL nomeado
schema.sql              schema completo de instalação nova
static/                 painel admin, páginas públicas e templates de e-mail
i18n/                   traduções
tests/                  E2E com Playwright
deploy/                 Dockerfile, Caddyfile, Tailscale, backup, testes e manual
docker-compose.prod.yml stack de produção
CLAUDE.md, .claude/     regras de engenharia para assistentes de código
```

## Fluxo de contribuição

1. Crie uma branch a partir de `main`.
2. Abra um pull request com o que mudou, por quê e como foi verificado.

O Dependabot propõe atualizações semanais de módulos Go, pacotes, imagens e actions. O PR-Agent comenta a revisão nos pull requests quando o secret `OPENAI_KEY` está cadastrado; quem tem acesso ao repositório pode pedir outra com o comentário `/review`.

## Documentação

| Documento | Conteúdo |
|---|---|
| [`deploy/README.md`](deploy/README.md) | Manual de operação: instalação, checklist do painel, backup, restauração, solução de problemas |
| [`CLAUDE.md`](CLAUDE.md) | Arquitetura, fluxo de dados, comandos e regras de engenharia |
| [`docs/swagger/collections.yaml`](docs/swagger/collections.yaml) | Contrato OpenAPI da API |
| [Documentação oficial do listmonk](https://listmonk.app/docs) | Recursos da aplicação, templates e API |

## Licença e créditos

Baseado no [listmonk](https://github.com/knadh/listmonk), criado por Kailash Nadh e colaboradores. Distribuído sob a licença [AGPL-3.0](LICENSE): quem receber este software, ou usá-lo por rede, tem direito ao código-fonte completo desta versão sob a mesma licença.
