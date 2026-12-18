#!/bin/sh
# Backup do Postgres do listmonk. Modos: loop (padrao), once e sync (so espelho offsite).
# Retencao: 7 diarios e 4 semanais. Espelha /backups em /offsite (falha so e registrada).
set -eu

BACKUP_DIR=/backups
OFFSITE_DIR=/offsite
SENTINEL=.listmonk-offsite
KEEP_DAILY=7
KEEP_WEEKLY=4

log() { echo "$(date '+%Y-%m-%d %H:%M:%S') $*"; }

# BACKUP_HOUR: so digitos, sem zeros a esquerda (evita erro octal), entre 0 e 23.
BACKUP_HOUR=$(printf '%s' "${BACKUP_HOUR:-3}" | sed 's/^0*//')
case "${BACKUP_HOUR:=0}" in
  *[!0-9]*) log "ERRO BACKUP_HOUR invalido (use 0 a 23)"; exit 2 ;;
esac
[ "$BACKUP_HOUR" -le 23 ] || { log "ERRO BACKUP_HOUR invalido (use 0 a 23)"; exit 2; }

# Remove os arquivos mais antigos (por nome) de $1, mantendo $2.
prune() {
  total=$(ls -1d "$1"/*.dump 2>/dev/null | wc -l)
  [ "$total" -gt "$2" ] || return 0
  ls -1d "$1"/*.dump | sort | sed -n "1,$((total - $2))p" | {
    st=0
    while read -r old; do rm -f "$old" || st=1; done
    exit "$st"
  }
}

# Espelha daily/ e weekly/ em /offsite. Cada comando falha explicitamente: o chamador registra o erro.
# Copia atomica (.tmp + mv); copia de tamanho diferente e refeita; poda do offsite por contagem.
offsite_sync() {
  [ -e "$OFFSITE_DIR/$SENTINEL" ] \
    || { echo "arquivo $SENTINEL ausente em $OFFSITE_DIR (pasta do Windows nao montada?)"; return 1; }
  for sub in daily weekly; do
    mkdir -p "$OFFSITE_DIR/$sub" || return 1
    rm -f "$OFFSITE_DIR/$sub"/*.tmp || return 1
    for f in "$BACKUP_DIR/$sub"/*.dump; do
      [ -e "$f" ] || continue
      dest="$OFFSITE_DIR/$sub/${f##*/}"
      if [ -e "$dest" ] && [ "$(wc -c < "$f")" = "$(wc -c < "$dest")" ]; then continue; fi
      cp "$f" "$dest.tmp" && mv "$dest.tmp" "$dest" || return 1
    done
  done
  # Retencao propria do offsite (mesma regra do local); apagar o local nunca apaga o offsite.
  prune "$OFFSITE_DIR/daily" "$KEEP_DAILY" || return 1
  prune "$OFFSITE_DIR/weekly" "$KEEP_WEEKLY" || return 1
}

mirror() {
  rc=0
  out=$(offsite_sync 2>&1) || rc=$?
  if [ "$rc" -ne 0 ]; then log "ERRO offsite: $out"
  elif [ -n "$out" ]; then log "offsite: $out"
  fi
  return 0
}

backup() {
  stamp=$(date +%Y%m%d-%H%M)
  file="$BACKUP_DIR/daily/listmonk-$stamp.dump"
  mkdir -p "$BACKUP_DIR/daily" "$BACKUP_DIR/weekly"
  rm -f "$BACKUP_DIR"/daily/*.tmp
  PGPASSWORD=$(cat /run/secrets/db_password) pg_dump -h db -U listmonk -d listmonk -Fc -f "$file.tmp" \
    || { rm -f "$file.tmp"; log "ERRO pg_dump falhou"; return 1; }
  mv "$file.tmp" "$file"
  log "backup $file $(wc -c < "$file") bytes"

  [ "$(date +%u)" = 7 ] && cp "$file" "$BACKUP_DIR/weekly/" && log "semanal ${file##*/}"
  prune "$BACKUP_DIR/daily" "$KEEP_DAILY" || log "ERRO poda local daily"
  prune "$BACKUP_DIR/weekly" "$KEEP_WEEKLY" || log "ERRO poda local weekly"
  mirror
}

# Segundos ate a proxima ocorrencia de BACKUP_HOUR:00.
seconds_until_next() {
  h=$(date +%H); m=$(date +%M); s=$(date +%S)
  now=$(( ${h#0} * 3600 + ${m#0} * 60 + ${s#0} ))
  wait=$(( BACKUP_HOUR * 3600 - now ))
  [ "$wait" -gt 0 ] && echo "$wait" || echo $(( wait + 86400 ))
}

# Sai com 0 se nao ha dump local diario com menos de 24h (PC desligado na hora do backup).
stale() {
  [ -z "$(find "$BACKUP_DIR/daily" -name '*.dump' -mmin -1440 2>/dev/null | head -n1)" ]
}

case "${1:-loop}" in
  once) backup ;;
  sync) mirror ;;
  loop)
    while true; do
      if stale; then log "ultimo backup com mais de 24h ou ausente, rodando agora"; backup || true; fi
      wait=$(seconds_until_next)
      log "proximo backup em ${wait}s (as ${BACKUP_HOUR}:00)"
      sleep "$wait"
      backup || true
    done ;;
  *) echo "uso: backup.sh [loop|once|sync]" >&2; exit 2 ;;
esac
