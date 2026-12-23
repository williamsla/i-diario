#!/bin/bash
# Dispara post_avaliations:init por DOMAIN no container Docker.
# Sem ORDER, inicia asc e desc. Com ORDER=asc ou ORDER=desc, inicia só essa ordem.
# Cada domínio e ordem rodam uma vez por vez.
#
# Pré-requisito: stack em execução
#   docker compose -f docker-compose.production.yml --env-file .env.production up -d
#
# O watcher (script/post_avaliations_watch.sh) inicia o envio quando o container ativo sobe
# e encerra o envio quando esse container morre.
# Cron de segurança (a cada hora):
#   0 * * * * TZ=America/Sao_Paulo /var/www/idiario/script/post_avaliations_start.sh >> /var/www/idiario/log/post_avaliations_cron.log 2>&1
#
# Domínios: config/post_avaliations_domains

set -euo pipefail

export TZ="${TZ:-America/Sao_Paulo}"

ROOT_DIR="${IDIARIO_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
cd "$ROOT_DIR"

COMPOSE="${COMPOSE:-docker compose -f docker-compose.production.yml --env-file .env.production}"

# Se COMPOSE_SERVICE vier preenchido, o chamador escolhe o slot.
# Sem isso, o envio segue o container que o Nginx está usando.
REQUESTED_SERVICE="${COMPOSE_SERVICE:-}"
COMPOSE_SERVICE=""
CONTAINER_NAME=""

LOG_DIR="${LOG_DIR:-$ROOT_DIR/log/post_avaliations}"
LOCK_DIR="${LOCK_DIR:-$ROOT_DIR/tmp/post_avaliations_locks}"
PAUSE_DIR="${PAUSE_DIR:-$ROOT_DIR/tmp/post_avaliations_paused}"

mkdir -p "$LOG_DIR" "$LOCK_DIR" "$PAUSE_DIR"

DOMAINS_FILE="${DOMAINS_FILE:-$ROOT_DIR/config/post_avaliations_domains}"
NIGHT_DOMAINS_FILE="${NIGHT_DOMAINS_FILE:-$ROOT_DIR/config/post_avaliations_conceptual_night_domains}"
CONCEPTUAL_NIGHT_DOMAINS=""

if [[ -f "$NIGHT_DOMAINS_FILE" ]]; then
  CONCEPTUAL_NIGHT_DOMAINS="$(grep -vE '^\s*($|#)' "$NIGHT_DOMAINS_FILE" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//' | paste -sd, -)"
fi

log() {
  echo "$(date '+%Y-%m-%d %H:%M:%S') $*"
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

# Usa o slot pedido pelo deploy/watcher. Sem pedido, usa o slot ativo do Nginx.
resolve_container() {
  local slot="$REQUESTED_SERVICE"

  if [[ -z "$slot" ]]; then
    slot="$(active_slot)"
  fi

  if [[ "$slot" != "app-blue" && "$slot" != "app-green" ]]; then
    log "[ERRO] Não foi possível identificar o slot ativo (blue/green)."
    exit 1
  fi

  COMPOSE_SERVICE="$slot"
  CONTAINER_NAME="idiario-${slot}"

  if ! docker ps --format '{{.Names}}' | grep -qx "$CONTAINER_NAME"; then
    log "[ERRO] Container ${CONTAINER_NAME} não está em execução."
    log "[ERRO] Suba o stack: docker compose -f docker-compose.production.yml --env-file .env.production up -d"
    exit 1
  fi

  log "[INFO] Usando container ${CONTAINER_NAME} (${COMPOSE_SERVICE})"
}

if [[ ! -f "$DOMAINS_FILE" ]]; then
  log "[ERRO] Arquivo não encontrado: ${DOMAINS_FILE}"
  if [[ -f "${DOMAINS_FILE}.example" ]]; then
    log "[ERRO] Copie o exemplo: cp ${DOMAINS_FILE}.example ${DOMAINS_FILE}"
  fi
  exit 1
fi

mapfile -t DOMAINS < <(grep -vE '^\s*($|#)' "$DOMAINS_FILE" | sed 's/^[[:space:]]*//;s/[[:space:]]*$//')

if [[ ${#DOMAINS[@]} -eq 0 ]]; then
  log "[ERRO] Nenhum domínio em ${DOMAINS_FILE}."
  exit 1
fi

safe_name() {
  echo "$1" | tr '.' '_' | tr -cd '[:alnum:]_-'
}

ensure_docker_running() {
  if ! command -v docker >/dev/null 2>&1; then
    log "[ERRO] Docker não instalado ou não está no PATH."
    exit 1
  fi

  if [[ ! -f "$ROOT_DIR/docker-compose.production.yml" ]]; then
    log "[ERRO] docker-compose.production.yml não encontrado em ${ROOT_DIR}"
    exit 1
  fi

  if [[ ! -f "$ROOT_DIR/.env.production" ]]; then
    log "[ERRO] .env.production não encontrado em ${ROOT_DIR}"
    exit 1
  fi

  if ! docker ps --format '{{.Names}}' 2>/dev/null | grep -qx "$CONTAINER_NAME"; then
    log "[ERRO] Container ${CONTAINER_NAME} não está em execução."
    exit 1
  fi
}

domain_is_running() {
  local domain="$1"
  local order="$2"
  $COMPOSE exec -T "$COMPOSE_SERVICE" bash -c '
    set -euo pipefail
    domain="$1"
    order="$2"
    for pid in $(pgrep -f "post_avaliations:init" 2>/dev/null || true); do
      [[ -r "/proc/${pid}/environ" ]] || continue
      env_dump="$(tr "\0" "\n" < "/proc/${pid}/environ")"
      echo "$env_dump" | grep -qx "DOMAIN=${domain}" || continue
      if echo "$env_dump" | grep -qx "ORDER=${order}"; then
        exit 0
      fi
      # Processo antigo sem ORDER conta como asc.
      if [[ "$order" == "asc" ]] && ! echo "$env_dump" | grep -q "^ORDER="; then
        exit 0
      fi
    done
    exit 1
  ' -- "$domain" "$order"
}

start_domain() {
  local domain="$1"
  local order="$2"
  local safe log_file lock_file

  safe="$(safe_name "$domain")"
  if [[ "$order" == "asc" ]]; then
    log_file="${LOG_DIR}/${safe}.log"
    lock_file="${LOCK_DIR}/${safe}.lock"
  else
    log_file="${LOG_DIR}/${safe}.${order}.log"
    lock_file="${LOCK_DIR}/${safe}.${order}.lock"
  fi

  if [[ -f "${PAUSE_DIR}/${safe}.${order}" ]]; then
    log "[SKIP] ${domain} ORDER=${order} — pausado por post_avaliations_stop.sh."
    return 0
  fi

  exec 9>"$lock_file"
  if ! flock -n 9; then
    log "[SKIP] ${domain} ORDER=${order} — script já rodando para este domínio (flock)."
    return 0
  fi

  if domain_is_running "$domain" "$order"; then
    log "[SKIP] ${domain} ORDER=${order} — post_avaliations:init já em execução no container."
    return 0
  fi

  log "[START] ${domain} ORDER=${order} → ${log_file}"

  nohup $COMPOSE exec -T "$COMPOSE_SERVICE" \
    env RAILS_ENV=production DOMAIN="$domain" ORDER="$order" \
    CONCEPTUAL_NIGHT_DOMAINS="$CONCEPTUAL_NIGHT_DOMAINS" \
    bundle exec rake post_avaliations:init \
    >>"$log_file" 2>&1 &

  disown || true
}

# 🔹 Ordem correta
resolve_container
ensure_docker_running

if [[ -n "${ORDER:-}" ]]; then
  if [[ "$ORDER" != "asc" && "$ORDER" != "desc" ]]; then
    log "[ERRO] ORDER deve ser asc ou desc."
    exit 1
  fi
  ORDERS=("$ORDER")
else
  ORDERS=(asc desc)
fi

log "===== post_avaliations_start (${#DOMAINS[@]} domínio(s), ordens ${ORDERS[*]}, docker/${COMPOSE_SERVICE}, ${DOMAINS_FILE}) ====="

for domain in "${DOMAINS[@]}"; do
  [[ -n "$domain" ]] || continue
  for order in "${ORDERS[@]}"; do
    start_domain "$domain" "$order"
  done
done

log "===== fim ====="