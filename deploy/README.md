# listmonk em produção (Docker na WSL)

Manual de operação da stack definida em `docker-compose.prod.yml`. Todos os comandos rodam no shell do Ubuntu da WSL, na raiz do projeto (`/mnt/c/Users/<usuario>/Desktop/listmonk-master`).

Atalho usado neste manual:

```sh
DC="docker compose -f docker-compose.prod.yml --env-file deploy/.env"
```

## Serviços

| Serviço | Função |
|---|---|
| `app` | listmonk compilado desta pasta (imagem `listmonk-local:${LISTMONK_VERSION}`), usuário 1000, sem root |
| `db` | Postgres 17, volume `listmonk-db`, sem porta publicada |
| `tailscale` | Publica o site na internet por Funnel, hostname `${TS_HOSTNAME}` |
| `caddy` | Proxy interno (rede `internal`, porta 8080, sem porta publicada, admin API desligada) que repassa só as rotas públicas ao `app` e responde 404 para o resto. O `tailscale` o alcança em `http://caddy:8080` |
| `backup` | `pg_dump` diário, retenção local e cópia para uma pasta do Windows |

O painel `/admin` nunca passa pelo Funnel. Ele só abre no navegador do Windows, por `127.0.0.1`.

## Pré-requisitos

1. Windows 11 com WSL2 e uma distro Ubuntu.
2. Docker Engine instalado no Ubuntu (ou Docker Desktop com backend WSL) e o plugin `docker compose`.
3. Conta Tailscale com a tailnet já criada.
4. Conta Gmail com verificação em duas etapas ativa e uma senha de app gerada para o listmonk.
5. Pasta de backup no Windows: `C:\Users\<usuario>\Backups\listmonk`. Recomenda-se apontar `BACKUP_HOST_DIR` para uma pasta sincronizada com a nuvem (OneDrive ou Google Drive), para que uma falha de disco não perca as duas cópias. Os dumps contêm a senha de app do Gmail: trate a pasta como sensível.

## Primeira instalação

### 1. Variáveis

```sh
cp deploy/.env.example deploy/.env
```

Revise `deploy/.env`:

| Variável | Uso |
|---|---|
| `LISTMONK_VERSION` | Tag da imagem local. Padrão `v7.0.0-local` |
| `LISTMONK_ADMIN_USER` | Usuário do administrador inicial |
| `TZ` | Fuso dos containers |
| `TS_HOSTNAME` | Nome da máquina na tailnet. Defina uma vez e não mude |
| `BACKUP_HOST_DIR` | Pasta do Windows vista da WSL (`/mnt/c/Users/<usuario>/Backups/listmonk`) |
| `BACKUP_HOUR` | Hora do backup diário, de 0 a 23 |
| `APP_HOST_PORT` | Porta local do painel. Padrão 9000 |

### 2. Porta do painel (`APP_HOST_PORT`)

O painel fica em `127.0.0.1:${APP_HOST_PORT:-9000}`, ou seja, em `http://localhost:<APP_HOST_PORT>/admin`. Sem a variável, a porta é 9000. Nesta máquina a 9000 pode estar ocupada por outra stack (por exemplo o ambiente de dev), então `deploy/.env` define `APP_HOST_PORT=9100` e o painel abre em `http://localhost:9100/admin`.

Para trocar a porta:

1. Edite `APP_HOST_PORT` em `deploy/.env` (descomente a linha de exemplo).
2. Rode `$DC up -d --no-build app`.

Para ler a porta configurada nos comandos deste manual:

```sh
PORT=$(grep -s '^APP_HOST_PORT=' deploy/.env | cut -d= -f2); PORT=${PORT:-9000}
```

### 3. Segredos

Os segredos ficam em `deploy/secrets/`, ignorada pelo controle de versão. Gere os dois primeiros e nunca os imprima nem os envie por chat.

```sh
mkdir -p deploy/secrets
openssl rand -base64 24 | tr -d '\n' > deploy/secrets/db_password
openssl rand -base64 24 | tr -d '\n' > deploy/secrets/admin_password
chmod 600 deploy/secrets/*
```

O terceiro, `deploy/secrets/ts_authkey`, recebe a auth key do Tailscale (passo seguinte). O arquivo `ts_authkey` precisa existir antes do primeiro `up`: sem ele o compose falha de imediato. Grave a chave real no passo 4. Sem uma chave real, o container `tailscale` reinicia em laço, o que é esperado até a chave existir.

A senha do administrador inicial é a de `deploy/secrets/admin_password`. Ela só vale na primeira criação do banco. Depois, troque pelo painel.

### 4. Preparar a tailnet

No painel de administração do Tailscale:

1. Em DNS, habilite os certificados HTTPS.
2. Na política da tailnet, crie a tag em `tagOwners`: `"tag:listmonk": ["autogroup:admin"]`.
3. Na política, adicione o atributo `funnel` para a tag em `nodeAttrs`: `{"target": ["tag:listmonk"], "attr": ["funnel"]}`.
4. Em Settings, Keys, gere uma auth key reutilizável, não efêmera, com a tag `tag:listmonk`.
5. Grave a chave em `deploy/secrets/ts_authkey`, sem quebra de linha final.

O endereço público fica `https://<TS_HOSTNAME>.<tailnet>.ts.net`.

### 5. Subir

Numa WSL limpa a imagem ainda não existe. Antes do primeiro `up`, construa-a (veja "Construir a imagem" abaixo):

```sh
$DC build app
```

Crie a pasta de backup e o sentinela do offsite, também antes do primeiro `up` (o compose recusa subir sem `BACKUP_HOST_DIR`, e a cópia offsite só roda com o sentinela):

```sh
BACKUP_HOST_DIR=$(grep '^BACKUP_HOST_DIR=' deploy/.env | cut -d= -f2)
mkdir -p "$BACKUP_HOST_DIR"
touch "$BACKUP_HOST_DIR/.listmonk-offsite"
```

O uso normal nunca recompila:

```sh
$DC up -d --no-build
```

Se a auth key real só foi gravada depois do primeiro `up`, recrie os dois serviços. Se ela já estava gravada, pule este bloco:

```sh
$DC up -d --force-recreate tailscale
```

Confira o Funnel:

```sh
$DC exec tailscale tailscale funnel status
```

Ele deve listar o endereço `ts.net` apontando para `http://caddy:8080`. Para conferir que o tailscale alcança o Caddy: `$DC exec tailscale wget -qO- http://caddy:8080/health` deve devolver `{"data":true}`.

Confira a saúde (com `PORT` definida como na seção anterior):

```sh
$DC ps
curl -s http://localhost:$PORT/health
```

### Construir a imagem

O build do front-end (vite do editor de e-mail) consome muita memória. Construa só com memória livre suficiente.

1. O `%UserProfile%\.wslconfig` já tem `memory=5GB` e `swap=4GB`. Aplique mudanças com `wsl --shutdown` no PowerShell.
2. Se houver pouca memória livre, pare as outras stacks antes do build e suba de novo depois.
3. O Docker não tem `buildx` neste ambiente e usa o builder clássico, o que funciona. Opcionalmente, instale o buildx (rode com sudo): `sudo apt-get install docker-buildx`.

```sh
$DC build app
```

Nunca use a tag `latest`.

## Checklist pós-instalação

Faça uma vez, em `http://localhost:<APP_HOST_PORT>/admin/settings` (aqui, `http://localhost:9100/admin/settings`), antes do primeiro envio. Em especial, a assinatura e a validade dos links (Segurança) devem estar ajustadas antes do primeiro envio.

Os nomes abaixo são os rótulos do painel em português (abas Geral, Desempenho, Segurança, Privacidade e SMTP).

| Aba, campo (chave no banco) | Valor |
|---|---|
| Geral, URL base (`app.root_url`) | O endereço do Funnel, `https://<TS_HOSTNAME>.<tailnet>.ts.net`. Defina uma única vez e nunca mais altere, pois e-mails já enviados guardam esse endereço nos links de descadastro |
| Geral, Endereços de e-mail do remetente (`app.from_email`) | Igual à conta Gmail autenticada, por exemplo `Nome <conta@gmail.com>` |
| Desempenho, Concorrência (`app.concurrency`) | `1` |
| Desempenho, Taxa de mensagens (`app.message_rate`) | `1` |
| Desempenho, Habilitar limite da janela deslizante (`app.message_sliding_window`) | Ligado |
| Desempenho, Duração (`app.message_sliding_window_duration`) | `24h` |
| Desempenho, Max. mensagens (`app.message_sliding_window_rate`) | `250` |
| Geral, Habilitar a página pública de inscrição (`app.enable_public_subscription_page`) | Desligado (todas as listas são privadas) |
| Segurança, Assinar links externos (`security.signed_links`) | Ligado |
| Segurança, Validade dos links (`security.signed_links`) | `0` (não expira) |
| Privacidade, Incluir cabeçalho `List-Unsubscribe` (`privacy.unsubscribe_header`) | Ligado |
| SMTP, Host | `smtp.gmail.com` |
| SMTP, Porta | `587` |
| SMTP, Protocolo Autenticação | `LOGIN` |
| SMTP, Usuário | O endereço Gmail |
| SMTP, Senha | A senha de app do Gmail |
| SMTP, TLS | `STARTTLS` |
| SMTP, Máx. Conexões (`max_conns`) | `1` |

O link "Gmail" abaixo dos campos de Host e Porta preenche o servidor e a porta de uma vez.

Depois:

1. Na conta do administrador, ative TOTP (autenticação em duas etapas) e troque a senha inicial por uma senha forte.
2. Envie um e-mail de teste pelo SMTP. Ele conta na cota diária do Gmail.

No banco, `security.signed_links` fica `{"enabled": true, "ttl": "0"}`. Confira pela consulta abaixo. Ajuste a assinatura e a validade dos links antes do primeiro envio.

Para conferir o que foi gravado:

```sh
$DC exec -T db psql -U listmonk -tAc "select key, value from settings where key in ('app.root_url','app.enable_public_subscription_page','security.signed_links','app.concurrency','app.message_rate','app.message_sliding_window','app.message_sliding_window_duration','app.message_sliding_window_rate','privacy.unsubscribe_header') order by key"
```

### Como o limite protege a cota

O Gmail pessoal aceita cerca de 500 destinatários por dia. A janela de 24h com 250 deixa folga para e-mails de teste, confirmações de opt-in e notificações, que contam na cota mas não passam pela janela. A janela do listmonk é fixa, ancorada no início do app e mantida em memória: qualquer reinício do app zera o contador. No pior caso, portanto, saem 2 x 250 envios em qualquer período de 24h, além de testes, opt-ins e notificações. O listmonk pausa ao atingir 250 e retoma sozinho quando a janela libera, desde que a máquina esteja ligada.

Regra de operação: divida a lista em campanhas de no máximo 225 destinatários, enviadas em dias diferentes, e evite reiniciar o app durante um envio. Os 250 em 24h ficam como rede de segurança. Teste o reinício no meio de uma campanha apenas numa lista de teste com 2 ou 3 endereços.

## Importar assinantes

Use o arquivo `deploy/exemplo-importacao.csv` como modelo. Colunas: `email`, `name` e `attributes` (JSON opcional).

1. Crie uma lista do tipo `private` com opt-in `single`.
2. Abra `/admin/subscribers/import`.
3. Escolha a lista e o modo de assinatura. Use o status `confirmed` somente se já houver consentimento prévio de cada pessoa, obtido fora do listmonk. Sem consentimento prévio, não use `confirmed`: use opt-in e aceite que as confirmações consomem cota do Gmail.
4. Envie o CSV.

## Manter a WSL ativa

Campanhas só avançam enquanto a WSL e os containers estiverem ligados. O `%UserProfile%\.wslconfig` já traz estas configurações:

```ini
[general]
instanceIdleTimeout=-1

[wsl2]
vmIdleTimeout=-1
```

Elas impedem que a distro e a VM desliguem por ociosidade.

Para iniciar a distro no logon do Windows, crie uma tarefa no Agendador de Tarefas:

1. Gatilho: ao fazer logon do usuário.
2. Ação: programa `wsl.exe`, argumentos `-d Ubuntu -e true`.
3. Marque a execução apenas com o usuário conectado.

Os containers têm `restart: unless-stopped` e sobem sozinhos com o Docker. Se o Docker não iniciar com a distro, habilite o serviço (`sudo systemctl enable docker`).

## Operação diária

```sh
$DC ps                          # estado e saúde
$DC logs -f --tail 100 app      # logs do listmonk
$DC logs --tail 50 backup       # logs do backup
$DC up -d --no-build            # subir ou reconciliar sem recompilar
$DC stop                        # parar tudo sem apagar dados
```

Verificação semanal do backup:

```sh
ls -lt backups/daily | head                     # dumps locais recentes
ls -lt "$BACKUP_HOST_DIR/daily" | head          # espelho offsite (BACKUP_HOST_DIR de deploy/.env)
$DC logs backup | grep ERRO                     # nenhum erro esperado
```

Nunca use `down -v`: ele apaga os volumes com o banco e o estado do Tailscale.

## Allowlist do Caddy

O Caddy repassa ao app só estas rotas: `/subscription/*`, `/link/*`, `/campaign/*`, `/archive`, `/archive/*`, `/archive.xml`, `/api/public/*`, `/public/*`, `/uploads/*`, `/health`, `/robots.txt` e `/`. O resto responde 404 com o cabeçalho `X-Blocked: 1`.

Webhooks de bounce (`/webhooks/service/*`) e OIDC (`/auth/oidc`) ficam fora de propósito. Se um dia forem ativados, inclua as rotas no `@public` de `deploy/Caddyfile`.

Teste a allowlist depois de qualquer mudança no `Caddyfile`:

```sh
sh deploy/tests/allowlist.sh
```

O resultado esperado termina em `PASS`.

## Backup

O serviço `backup` roda `deploy/backup/backup.sh` em três modos:

| Modo | Efeito |
|---|---|
| `loop` | Serviço padrão. Faz um backup por dia, na hora `BACKUP_HOUR`. Se o último dump local tiver mais de 24h (PC desligado na hora), roda um backup imediato ao iniciar e antes de cada espera |
| `once` | Um backup manual agora |
| `sync` | Só espelha a cópia offsite, sem novo dump |

Backup manual:

```sh
$DC exec backup sh /backup.sh once
```

Retenção: 7 diários e 4 semanais, locais em `backups/` e no offsite, cada um com sua poda. Apagar o local não apaga o offsite.

A cópia offsite só acontece se o arquivo sentinela `.listmonk-offsite` existir em `BACKUP_HOST_DIR` (`C:\Users\<usuario>\Backups\listmonk`). Ele evita gravar numa pasta que não esteja montada. Nunca apague esse arquivo. A cópia usa arquivo `.tmp` e `mv`, com conferência de tamanho.

Erros da cópia aparecem como `ERRO offsite` nos logs:

```sh
$DC logs backup | grep "ERRO offsite"
```

Um erro de offsite não derruba o serviço: o dump local continua sendo gerado.

O dump contém a senha de app do Gmail (ela fica na tabela `settings`). Trate a pasta de backup como sensível.

## Atualização

1. Faça um backup antes:

   ```sh
   $DC exec backup sh /backup.sh once
   ```

2. Confira que o dump foi gerado e copiado: `$DC logs --tail 5 backup`.
3. Libere memória para o build (veja "Construir a imagem") e reconstrua:

   ```sh
   $DC build app
   ```

4. Suba sem recompilar. As migrações rodam sozinhas por `--upgrade`:

   ```sh
   $DC up -d --no-build app
   ```

5. Confira `$DC ps` e `/health`.

Se mudar `LISTMONK_VERSION`, a tag da imagem muda junto. Use sempre uma versão explícita.

## Restauração

Teste a restauração num banco temporário antes de precisar dela de verdade. O dump está em `backups/daily/` (ou na pasta do Windows, em `daily/`).

Restaurar num banco temporário, para conferência:

```sh
F=listmonk-AAAAMMDD-HHMM.dump   # nome do arquivo em backups/daily
$DC exec -T db createdb -U listmonk listmonk_restore
$DC exec -T db pg_restore -U listmonk -d listmonk_restore --no-owner < backups/daily/$F
$DC exec -T db psql -U listmonk -d listmonk_restore -tAc "select count(*) from subscribers"
$DC exec -T db dropdb -U listmonk listmonk_restore
```

Restaurar de verdade sobre a produção (o banco atual é substituído):

```sh
F=listmonk-AAAAMMDD-HHMM.dump   # nome do arquivo em backups/daily
$DC stop app backup
$DC exec -T db dropdb -U listmonk listmonk
$DC exec -T db createdb -U listmonk listmonk
$DC exec -T db pg_restore -U listmonk -d listmonk --no-owner < backups/daily/$F
$DC up -d --no-build
```

Confirme `curl -s http://localhost:$PORT/health` e a contagem de assinantes depois.

## Solução de problemas

| Sintoma | Causa provável e ação |
|---|---|
| `tailscale` reinicia em laço | `deploy/secrets/ts_authkey` ainda sem chave real. Grave a chave e, se ela veio depois do primeiro `up`, rode `$DC up -d --force-recreate tailscale` |
| Erro de autenticação no log do `tailscale` com a chave correta | O mecanismo `file:` de `TS_AUTHKEY` pode ser a causa. Confira que a chave não tem quebra de linha e que a imagem é a `tailscale/tailscale:v1.90.9`. Como alternativa, faça o login uma vez com `$DC exec tailscale tailscale up --auth-key=file:/run/secrets/ts_authkey --hostname=listmonk --advertise-tags=tag:listmonk` |
| Funnel responde 502 | O `caddy` está parado ou fora da rede `internal`. Rode `$DC up -d --no-build` e teste `$DC exec tailscale wget -qO- http://caddy:8080/health` |
| Funnel sem endereço público | HTTPS, atributo `funnel` ou tag `tag:listmonk` ausentes na tailnet. Revise a seção "Preparar a tailnet" |
| Funnel ligado, mas o navegador externo diz "não foi possível estabelecer uma conexão segura" | O nó não recebe as conexões do relay. O `tailscale` precisa rodar em modo kernel (`TS_USERSPACE: "false"`, `cap_add: [NET_ADMIN]` e `/dev/net/tun` no compose); em modo userspace o Funnel não funcionou aqui. Confira também o certificado com `$DC exec tailscale ls /var/lib/tailscale/certs` e, se estiver vazio, emita com `$DC exec tailscale tailscale cert listmonk.<tailnet>.ts.net` |
| Funnel abre no celular (dados móveis), mas não deste PC | Bloqueio da rede local ao relay da Tailscale. Não afeta os assinantes. Teste sempre de fora da rede |
| Compose falha com "defina BACKUP_HOST_DIR" ou segredo ausente | Falha rápida intencional. Complete `deploy/.env` e `deploy/secrets/` |
| Build do `app` termina com "killed" | Falta de memória no vite. Pare outras stacks e tente de novo |
| `ERRO offsite` nos logs do `backup` | Pasta do Windows indisponível ou sentinela `.listmonk-offsite` ausente. Corrija e rode `$DC exec backup sh /backup.sh sync` |
| Painel não abre na porta esperada | A porta local é `APP_HOST_PORT` de `deploy/.env` (padrão 9000; aqui, 9100) |

## Limitações conhecidas

1. Links de recuperação de senha e notificações do administrador (campanha, importação) usam o `root_url`. Pelo Funnel, essas rotas de `/admin` respondem 404. Abra o link trocando o host e a porta por `localhost:<APP_HOST_PORT>` (aqui, `localhost:9100`).
2. Campanhas só avançam com a máquina ligada, a WSL ativa e os containers no ar. Campanhas agendadas só disparam nesse estado.
3. A cota diária do Gmail inclui e-mails de teste, confirmações de opt-in e notificações. A janela de 250 não os contabiliza.
4. Não há processamento de bounces: o Gmail pessoal não oferece webhook.
