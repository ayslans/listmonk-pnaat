#!/bin/sh
# Testa a allowlist do Caddy. As requisicoes saem de dentro do container caddy
# para o proprio Caddy em 127.0.0.1:8080 (o caddy so existe na rede interna).
# Uso: sh deploy/tests/allowlist.sh [servico]   (padrao: caddy)
# As requisicoes sao enviadas cruas via nc para o caminho chegar ao servidor sem
# normalizacao do cliente (wget normaliza "..").
DC="docker compose -f docker-compose.prod.yml --env-file deploy/.env"
SVC="${1:-caddy}"

req() { # $1 = rota; imprime a resposta (cabecalhos)
  $DC exec -T "$SVC" sh -c 'printf "GET %s HTTP/1.0\r\nHost: x\r\n\r\n" "$0" | nc -w 5 127.0.0.1 8080' "$1" 2>&1 | tr -d '\r'
}

fail=0
check_blocked() {
  out=$(req "$1")
  status=$(printf '%s\n' "$out" | head -n1 | cut -d' ' -f2)
  if [ "$status" = 404 ] && printf '%s\n' "$out" | grep -qi '^X-Blocked: 1'; then
    echo "OK   $1 bloqueado (404 Caddy)"
  else
    echo "FAIL $1 deveria ser 404 do Caddy, veio: $(printf '%s\n' "$out" | head -n1)"; fail=1
  fi
}
check_allowed() {
  out=$(req "$1")
  status=$(printf '%s\n' "$out" | head -n1 | cut -d' ' -f2)
  if [ -n "$status" ] && ! printf '%s\n' "$out" | grep -qi '^X-Blocked: 1'; then
    echo "OK   $1 repassado ao app (status $status)"
  else
    echo "FAIL $1 deveria chegar ao app, veio: $(printf '%s\n' "$out" | head -n1)"; fail=1
  fi
}

for r in /admin /admin/ /admin/login /ADMIN /api/settings /api/subscribers \
         /api/public/../settings /subscription/../admin /api/mcp \
         //admin /admin%2F /%2e%2e/admin /api/public/%2e%2e/settings \
         /subscription/%2e%2e/admin /%61dmin; do
  check_blocked "$r"; [ $fail = 0 ] || exit 1
done
for r in /health /robots.txt / /subscription/form /api/public/lists /archive; do
  check_allowed "$r"; [ $fail = 0 ] || exit 1
done
echo PASS
