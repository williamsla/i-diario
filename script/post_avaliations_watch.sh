#!/bin/bash
# Mantém o envio automático preso ao container ativo.
# Quando o slot morre, encerra o post_avaliations:init.
# Quando o slot ativo sobe de novo, dispara o envio outra vez.
#
# O deploy (docker/deploy-zero-downtime.sh) instala e reinicia
# idiario-post-avaliations.service.

set -euo pipefail

export TZ="${TZ:-America/Sao_Paulo}"

ROOT_DIR="${IDIARIO_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
cd "$ROOT_DIR"

LOG_DIR="${LOG_DIR:-$ROOT_DIR/log/post_avaliations}"
mkdir -p "$LOG_DIR"

log() {
  echo "$(date '+%Y-%m-%d %H:%M:%S') $*" | tee -a "$LOG_DIR/watch.log"
}

active_slot() {
  local slot=""

  if docker ps --format '{{.Names}}' | grep -qx "idiario-nginx-prod"; then
    slot="$(docker exec idiario-nginx-prod grep -oE 'app-(blue|green)' /etc/nginx/conf.d/default.conf | head -1 || true)"
  fi

  if [[ -z "$slot" && -f "$ROOT_DIR/docker/nginx.conf" ]]; then
    slot="$(grep -oE 'app-(blue|green)' "$ROOT_DIR/docker/nginx.conf" | head -1 || true)"
  fi

  printf '%s' "$slot"
}

slot_from_container() {
  case "$1" in
    idiario-app-blue) printf 'app-blue' ;;
    idiario-app-green) printf 'app-green' ;;
    *) printf '' ;;
  esac
}

stop_posting() {
  local service="$1"
  local container="idiario-${service}"

  log "[STOP] Encerrando post_avaliations:init de ${service}"

  pkill -f "exec -T ${service} .*post_avaliations:init" 2>/dev/null || true

  if docker ps --format '{{.Names}}' | grep -qx "$container"; then
    docker exec "$container" bash -c 'pkill -f "post_avaliations:init" || true' 2>/dev/null || true
  fi
}

wait_healthy() {
  local container="$1"
  local timeout="${2:-600}"
  local elapsed=0
  local status

  while [ "$elapsed" -lt "$timeout" ]; do
    status="$(docker inspect --format='{{.State.Health.Status}}' "$container" 2>/dev/null || echo missing)"
    if [ "$status" = "healthy" ]; then
      return 0
    fi
    if [ "$status" = "missing" ]; then
      return 1
    fi
    sleep 5
    elapsed=$((elapsed + 5))
  done

  return 1
}

start_posting() {
  local service="$1"
  local container="idiario-${service}"

  if ! wait_healthy "$container"; then
    log "[ERRO] ${container} não ficou saudável. Envio não iniciado."
    return 0
  fi

  if [ "$(active_slot)" != "$service" ]; then
    log "[SKIP] ${container} subiu, mas o Nginx ainda não aponta para ${service}."
    return 0
  fi

  log "[START] ${container} ativo. Disparando envio automático asc e desc."
  COMPOSE_SERVICE="$service" "$ROOT_DIR/script/post_avaliations_start.sh" || true
}

sync_active_slot() {
  local slot
  slot="$(active_slot)"

  if [ "$slot" != "app-blue" ] && [ "$slot" != "app-green" ]; then
    log "[ERRO] Slot ativo do Nginx não identificado."
    return 0
  fi

  start_posting "$slot"
}

log "===== post_avaliations_watch iniciado ====="
sync_active_slot &

# Sem filtro de event: vários --filter event= são combinados com E e não casam.
docker events --format '{{.Action}} {{.Actor.Attributes.name}}' --filter type=container |
while read -r action name; do
  service="$(slot_from_container "$name")"
  [ -n "$service" ] || continue

  case "$action" in
    die|stop)
      stop_posting "$service"
      ;;
    start)
      # No deploy o container novo sobe antes da troca do Nginx.
      # Nesse caso o start é ignorado aqui e o deploy dispara o envio depois da troca.
      if [ "$(active_slot)" = "$service" ]; then
        start_posting "$service" &
      else
        log "[SKIP] ${name} iniciou fora do slot ativo."
      fi
      ;;
  esac
done
