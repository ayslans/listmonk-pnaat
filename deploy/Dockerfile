# Imagem de producao do listmonk, construida a partir do codigo local.

# Estagio 1: frontend (email-builder primeiro, pois o admin copia o dist dele).
FROM oven/bun:1.4.3 AS frontend
WORKDIR /src
COPY static/ static/
COPY i18n/ i18n/
RUN cd static/admin/assets/js/email-builder \
    && bun install --frozen-lockfile \
    && bun --bun run build
RUN cd static/admin \
    && bun install --frozen-lockfile \
    && bun run build

# Estagio 2: backend (compila o binario e embute os assets com stuffbin).
FROM golang:1.27.3-alpine AS backend
ARG LISTMONK_VERSION=v7.0.0-local
WORKDIR /src
COPY go.mod go.sum ./
RUN go mod download
RUN go install github.com/knadh/stuffbin/stuffbin@v1.3.0 \
    && test -x /go/bin/stuffbin
# Copia apenas o necessario (nunca deploy/ nem .superpowers), pois o builder classico ignora o dockerignore dedicado.
COPY cmd/ cmd/
COPY internal/ internal/
COPY models/ models/
COPY queries/ queries/
COPY static/ static/
COPY i18n/ i18n/
COPY schema.sql permissions.json config.toml.sample ./
COPY --from=frontend /src/static/admin/dist static/admin/dist
COPY --from=frontend /src/static/public/static/altcha.umd.js static/public/static/altcha.umd.js
RUN CGO_ENABLED=0 go build -o listmonk \
    -ldflags="-s -w -X 'main.buildString=${LISTMONK_VERSION} (local $(date -u +%Y%m%d%H%M%S))' -X 'main.versionString=${LISTMONK_VERSION}'" \
    ./cmd \
    && ls -l listmonk | sed 's/^/tamanho sem assets: /'
RUN /go/bin/stuffbin -a stuff -in listmonk -out listmonk \
    config.toml.sample \
    schema.sql queries:/queries permissions.json \
    static/public:/public \
    static/admin/views:/admin/views \
    static/admin/partials:/admin/partials \
    static/admin/dist:/admin/static \
    static/admin/i18n.txt:/admin/i18n.txt \
    static/email-templates \
    i18n:/i18n \
    && ls -l listmonk | sed 's/^/tamanho com assets: /' \
    && ls static/admin/dist | wc -l \
    && test -d static/admin/dist/js && test -d static/admin/dist/email-builder \
    && test -s static/public/static/altcha.umd.js

# Estagio 3: runtime minimo.
FROM alpine:3.22
RUN apk add --no-cache ca-certificates tzdata shadow su-exec \
    && addgroup -g 1000 app \
    && adduser -u 1000 -G app -s /bin/sh -D app
WORKDIR /listmonk
COPY --from=backend /src/listmonk .
COPY config.toml.sample config.toml
COPY docker-entrypoint.sh /usr/local/bin/docker-entrypoint.sh
RUN chmod +x /usr/local/bin/docker-entrypoint.sh \
    && mkdir -p /listmonk/uploads \
    && chown -R 1000:1000 /listmonk
EXPOSE 9000
ENTRYPOINT ["docker-entrypoint.sh"]
CMD ["./listmonk"]
