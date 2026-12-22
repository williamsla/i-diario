#!/bin/bash
# Encerra post_avaliations:init de um domínio e uma ordem.
# Uso:
#   script/post_avaliations_stop.sh <dominio> <asc|desc>
#
# Grava uma pausa para o start, o watcher e o deploy não religarem
# esse domínio nessa ordem. Para voltar:
#   rm -f tmp/post_avaliations_paused/<dominio_seguro>.<ordem>
#   ORDER=<ordem> script/post_avaliations_start.sh

set -euo pipefail

export TZ="${TZ:-America/Sao_Paulo}"

ROOT_DIR="${IDIARIO_ROOT:-$(cd "$(dirname "$0")/.." && pwd)}"
cd "$ROOT_DIR"

PAUSE_DIR="${PAUSE_DIR:-$ROOT_DIR/tmp/post_avaliations_paused}"
LOG_DIR="${LOG_DIR:-$ROOT_DIR/log/post_avaliations}"

mkdir -p "$PAUSE_DIR" "$LOG_DIR"

log() {
  echo "$(date '+%Y-%m-%d %H:%M:%S') $*"
}

usage() {
  log "[ERRO] Uso: $0 <dominio> <asc|desc>"
  exit 1
}

safe_name() {
  echo "$1" | tr '.' '_' | tr -cd '[:alnum:]_-'
}

cmdline_of() {
  local pid="$1"
  tr '\0' ' ' < "/proc/${pid}/cmdline" 2>/dev/null || true
}

matches_target() {
  local cmd="$1"
  local domain="$2"
  local order="$3"

  [[ "$cmd" == *"post_avaliations:init"* ]] || return 1
  [[ "$cmd" == *"DOMAIN=${domain} "* || "$cmd" == *"DOMAIN=${domain}" ]] || return 1

  if [[ "$cmd" == *"ORDER=${order} "* || "$cmd" == *"ORDER=${order}" ]]; then
    return 0
  fi

  # Processo antigo sem ORDER conta como asc.
  if [[ "$order" == "asc" && "$cmd" != *"ORDER="* ]]; then
    return 0
  fi

  return 1
}

stop_pid() {
  local pid="$1"

  kill "$pid" 2>/dev/null || true
  sleep 1
  if kill -0 "$pid" 2>/dev/null; then
    kill -9 "$pid" 2>/dev/null || true
  fi
}

stop_host_processes() {
  local domain="$1"
  local order="$2"
  local pid cmd stopped=0

  while read -r pid; do
    [[ -n "$pid" ]] || continue
    [[ "$pid" == "$$" ]] && continue
    cmd="$(cmdline_of "$pid")"
    if matches_target "$cmd" "$domain" "$order"; then
      log "[STOP] host pid ${pid} ${domain} ORDER=${order}"
      stop_pid "$pid"
      stopped=1
    fi
  done < <(pgrep -f "post_avaliations:init" || true)

  return 0
}

stop_container_processes() {
  local container="$1"
  local domain="$2"
  local order="$3"

  docker exec "$container" bash -c '
    set -euo pipefail
    domain="$1"
    order="$2"
    stopped=0
    for pid in $(pgrep -f "post_avaliations:init" 2>/dev/null || true); do
      [[ -r "/proc/${pid}/environ" ]] || continue
      env_dump="$(tr "\0" "\n" < "/proc/${pid}/environ")"
      echo "$env_dump" | grep -qx "DOMAIN=${domain}" || continue
      if echo "$env_dump" | grep -qx "ORDER=${order}"; then
        kill "$pid" 2>/dev/null || true
        stopped=1
        continue
      fi
      if [[ "$order" == "asc" ]] && ! echo "$env_dump" | grep -q "^ORDER="; then
        kill "$pid" 2>/dev/null || true
        stopped=1
      fi
    done
    if [[ "$stopped" -eq 1 ]]; then
      sleep 1
      for pid in $(pgrep -f "post_avaliations:init" 2>/dev/null || true); do
        [[ -r "/proc/${pid}/environ" ]] || continue
        env_dump="$(tr "\0" "\n" < "/proc/${pid}/environ")"
        echo "$env_dump" | grep -qx "DOMAIN=${domain}" || continue
        if echo "$env_dump" | grep -qx "ORDER=${order}"; then
          kill -9 "$pid" 2>/dev/null || true
        elif [[ "$order" == "asc" ]] && ! echo "$env_dump" | grep -q "^ORDER="; then
          kill -9 "$pid" 2>/dev/null || true
        fi
      done
    fi
  ' -- "$domain" "$order"
}

if [[ $# -ne 2 ]]; then
  usage
fi

DOMAIN="$1"
ORDER="$2"

if [[ -z "$DOMAIN" ]]; then
  usage
fi

if [[ "$ORDER" != "asc" && "$ORDER" != "desc" ]]; then
  log "[ERRO] A ordem deve ser asc ou desc."
  exit 1
fi

SAFE="$(safe_name "$DOMAIN")"
PAUSE_FILE="${PAUSE_DIR}/${SAFE}.${ORDER}"

# A pausa vem antes do kill para o watcher ou o cron não religarem no meio.
touch "$PAUSE_FILE"
log "[PAUSE] ${DOMAIN} ORDER=${ORDER}"

stop_host_processes "$DOMAIN" "$ORDER"

for container in idiario-app-blue idiario-app-green; do
  if docker ps --format '{{.Names}}' | grep -qx "$container"; then
    stop_container_processes "$container" "$DOMAIN" "$ORDER"
  fi
done

log "[STOP] ${DOMAIN} ORDER=${ORDER} encerrado. Os jobs já enfileirados no Sidekiq seguem."
log "[STOP] Para religar: rm -f ${PAUSE_FILE} && ORDER=${ORDER} ${ROOT_DIR}/script/post_avaliations_start.sh"
