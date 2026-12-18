#!/bin/sh
# Monta pages/docs a partir dos READMEs e gera o site em _site. Uso: sh pages/build.sh (na raiz do repositório).
set -eu
REPO=https://github.com/ayslans/listmonk-pnaat/blob/main
D=pages/docs
rm -rf "$D" && mkdir -p "$D/assets"
cp static/public/static/logo.svg "$D/assets/logo.svg"

# Links relativos que não existem no site viram links para o GitHub.
sed -e "s#](deploy/README.md)#](operacao.md)#g" \
    -e "s#](CLAUDE.md)#]($REPO/CLAUDE.md)#g" \
    -e "s#](LICENSE)#]($REPO/LICENSE)#g" \
    -e "s#](docs/swagger/collections.yaml)#]($REPO/docs/swagger/collections.yaml)#g" \
    README.md > "$D/index.md"
cp deploy/README.md "$D/operacao.md"

# Nenhum link relativo quebrado pode sobrar.
if grep -nE '\]\((\.\./|[A-Za-z_./-]+\.(md|yml|yaml|sh|json))\)' "$D/index.md" "$D/operacao.md" | grep -vE '\]\((index|operacao)\.md\)'; then
  echo "link relativo sem destino no site" >&2; exit 1
fi

mkdocs build --strict -f pages/mkdocs.yml
