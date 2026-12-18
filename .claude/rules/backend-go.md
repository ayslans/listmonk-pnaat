---
paths:
  - "cmd/**"
  - "internal/**"
  - "models/**"
  - "queries/**"
  - "schema.sql"
  - "permissions.json"
  - "i18n/**"
---

# Backend Go

Complementa `CLAUDE.md`. Vale para `cmd/`, `internal/`, `models/`, `queries/`, `schema.sql`, `permissions.json` e `i18n/`.

## Handler (camada HTTP)

Siga o formato de `cmd/lists.go`:

```go
func (a *App) UpdateList(c *echo.Context) error {
	user := auth.GetUser(c)

	id := getID(c)
	if err := user.HasListPerm(auth.PermTypeManage, id); err != nil {
		return err
	}

	var l models.List
	if err := c.Bind(&l); err != nil {
		return err
	}
	if err := a.validateListFields(l); err != nil {
		return err
	}

	out, err := a.core.UpdateList(id, l)
	if err != nil {
		return err
	}
	return c.JSON(http.StatusOK, okResp{out})
}
```

- Registre a rota em `cmd/handlers.go`, no grupo certo: páginas em `/admin` (com `a.adminPage`), API em `/api`, públicas no grupo sem auth.
- Rota com `:id` usa `hasID`. Rota sem checagem por lista usa `pm(handler, perms...)`. Rota de lista checa `HasListPerm` dentro do handler.
- Segmentos estáticos antes das rotas com parâmetro, como o comentário em `cmd/handlers.go` já exige.
- Validação no handler: `strHasLen(x, 1, stdInputMaxLen)`, enums por constante de `models`, `reUUID` para UUID. Erro de validação é `echo.NewHTTPError(http.StatusBadRequest, a.i18n.T(...))`.
- Retorne o erro do core sem embrulhar: ele já é echo.HTTPError com mensagem i18n.

## Core (regras e dados)

```go
if err := c.q.GetLists.Select(&out, typ, status, "id", getAll, pq.Array(permittedIDs)); err != nil {
	c.log.Printf("error fetching lists: %v", err)
	return nil, echo.NewHTTPError(http.StatusInternalServerError,
		c.i18n.Ts("globals.messages.errorFetching", "name", "{globals.terms.lists}", "error", pqErrMsg(err)))
}
```

- Todo método público devolve echo.HTTPError (ver o comentário do pacote em `internal/core/core.go`).
- Não encontrado: `sql.ErrNoRows` ou `RowsAffected() == 0` vira 404 com `globals.messages.notFound`.
- Arrays para o Postgres sempre por `pq.Array` ou `pq.StringArray`.
- Ordenação dinâmica só por `makeSearchQuery` com lista branca de campos (`listQuerySortFields` e similares). Nunca interpole `order_by` cru.
- Consulta arbitrária de assinantes: permissão `subscribers:sql_query` checada no handler, `sanitizeSQLExp` no core, execução em `BeginTxx` com `sql.TxOptions{ReadOnly: true}`. Não crie outro caminho para SQL livre.
- Dependência externa ao core entra por `core.Hooks` (como `SendOptinConfirmation`), nunca por import de `cmd`.

## SQL e queries

1. Escreva a query em `queries/<recurso>.sql` com cabeçalho `-- name: <nome-em-kebab>` e parâmetros `$1, $2`.
2. Adicione o campo em `models/queries.go`: `*sqlx.Stmt` com tag `query:"<nome>"`. Use `string` só para query com template `%order%` ou `%query%`, como `QuerySubscribers`.
3. Prefira um statement com CTE a várias idas ao banco. Escrita multi-tabela fora de um statement usa transação (`db.Beginx`, `defer tx.Rollback()`, `tx.Commit()`).
4. Leitura pesada de painel usa materialized view existente; não crie outra sem medir.

## Migração de schema

1. Altere `schema.sql`: instalação nova não roda migrações, recebe o schema pronto.
2. Crie a migração em `internal/migrations` com nome de versão (formato de `internal/migrations/v7.0.0.go`): `func V7_1_0(db *sqlx.DB, fs stuffbin.FileSystem, ko *koanf.Koanf, lo *log.Logger) error`.
3. Torne-a idempotente: `IF NOT EXISTS`, `ADD COLUMN IF NOT EXISTS`, `ON CONFLICT DO NOTHING`, `DROP CONSTRAINT IF EXISTS`. Ela pode rodar mais de uma vez.
4. Registre em `migList` de `cmd/upgrade.go`, em ordem, com versão maior que a última da lista.
5. Ajuste `LISTMONK_VERSION` em `deploy/.env` para a mesma versão com sufixo `-local`. Nunca use sufixo `-beta`, `-rc` ou `nightly`: o app passa a rodar migrações a cada boot sem registrá-las (`isNonFinalBuild`).
6. Faça backup antes de subir (ver `.claude/rules/deploy.md`).

## Setting nova

1. Valor padrão no `INSERT INTO settings` de `schema.sql`.
2. Insert idempotente da chave na migração.
3. Campo com tag JSON em `models/settings.go`.
4. Validação em `cmd/settings_validation.go`, com teste em `cmd/settings_validation_test.go`.
5. Leitura no boot por `ko` em `cmd/init.go`, passada ao pacote por `Opt` ou `Config`.

## Permissão nova

1. Constante em `internal/auth/models.go` (formato `recurso:acao`).
2. Entrada no grupo correspondente de `permissions.json`.
3. Uso em `cmd/handlers.go` com `pm(...)` e, se houver tela, `adminView.Can` em `cmd/views.go`.
4. Ferramenta MCP correspondente lista a mesma permissão em `Perms` (só filtra; quem garante é o handler).

## Envio e manager

- Nova forma de envio: pacote em `internal/messenger` que implementa `manager.Messenger` (`Name`, `Push`, `Flush`, `Close`), inicializado em `cmd/init.go` e anexado com `AddMessenger`. Não altere `internal/manager` para isso.
- Não remova nem adie `UpdateCampaignCounts`: é o checkpoint que impede reenvio após reinício.
- Respeite `MaxSendErrors` e a janela deslizante. Não crie caminho de envio em massa que contorne o manager.
- Concorrência: goroutines e canais já existentes no manager. Estado compartilhado em `App` usa o `sync.Mutex` embutido. Não crie goroutine sem dono nem sem condição de parada.

## MCP

- Ferramenta nova em `mcpTools` de `cmd/mcp.go` aponta para uma rota `/api` existente (`Method`, `Path`, `Args`). Não implemente lógica no MCP.
- Marque `Destructive: true` em qualquer ferramenta que apague ou altere dados em massa.

## i18n

- Chave nova só em `i18n/en.json`, em ordem alfabética dentro do grupo. As demais línguas caem no inglês por fallback (`cmd/i18n.go`).
- Go: `a.i18n.T("chave")` ou `a.i18n.Ts("chave", "nome", valor)`. Templates: `.L.T "chave"`.
- Nunca devolva texto fixo em inglês ao usuário; logs podem ficar em inglês.

## Testes Go

- Table-driven, no mesmo pacote, arquivo `<nome>_test.go`. Sem dependência de rede.
- Teste que precisa de Postgres roda no ambiente de dev (`make run-dev-docker`), nunca no banco de produção.
- Rode com o comando `GO` da seção Comandos do `CLAUDE.md`: `go test -cover ./internal/<pacote>/...` para medir a meta de 70% da lógica sem banco.
- Verificado em 2026-12-15: `go vet ./...` e `go test ./...` passam por esse comando (pacotes com teste: `cmd/`, `models/`, manager, i18n, subimporter, throttle, tmptokens, urlsign, bounce/mailbox).
