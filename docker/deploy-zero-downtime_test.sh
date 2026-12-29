#!/usr/bin/env bash
# Testa o deploy blue/green com Docker simulado.
# Não sobe container real e não altera o nginx.conf do repositório.

set -euo pipefail

ROOT="$(cd "$(dirname "$0")/.." && pwd)"
FAILURES=0

assert_eq() {
  local label="$1"
  local expected="$2"
  local actual="$3"
  if [ "$expected" != "$actual" ]; then
    echo "FALHOU: $label (esperado=$expected atual=$actual)"
    FAILURES=$((FAILURES + 1))
  else
    echo "OK: $label"
  fi
}

assert_contains() {
  local label="$1"
  local haystack="$2"
  local needle="$3"
  if [[ "$haystack" != *"$needle"* ]]; then
    echo "FALHOU: $label (não encontrou '$needle')"
    FAILURES=$((FAILURES + 1))
  else
    echo "OK: $label"
  fi
}

assert_not_contains() {
  local label="$1"
  local haystack="$2"
  local needle="$3"
  if [[ "$haystack" == *"$needle"* ]]; then
    echo "FALHOU: $label (encontrou '$needle')"
    FAILURES=$((FAILURES + 1))
  else
    echo "OK: $label"
  fi
}

setup_fixture() {
  FIXTURE="$(mktemp -d)"
  mkdir -p "$FIXTURE/docker" "$FIXTURE/script" "$FIXTURE/bin" "$FIXTURE/state"
  cp "$ROOT/docker/deploy-zero-downtime.sh" "$FIXTURE/docker/"
  cp "$ROOT/docker/nginx.conf" "$FIXTURE/docker/"
  cp "$ROOT/docker/idiario-post-avaliations.service" "$FIXTURE/docker/" 2>/dev/null || true
  printf '#!/bin/sh\nexit 0\n' > "$FIXTURE/script/post_avaliations_start.sh"
  printf '#!/bin/sh\nexit 0\n' > "$FIXTURE/script/post_avaliations_stop.sh"
  printf '#!/bin/sh\nexit 0\n' > "$FIXTURE/script/post_avaliations_watch.sh"
  chmod +x "$FIXTURE/docker/deploy-zero-downtime.sh" "$FIXTURE/script/"*.sh
  printf 'TAG=old\nAPP_PORT=3000\n' > "$FIXTURE/.env.production"
  printf 'services: {}\n' > "$FIXTURE/docker-compose.production.yml"
  printf 'app-blue\n' > "$FIXTURE/state/nginx_slot"
  : > "$FIXTURE/state/docker.log"

  cat > "$FIXTURE/bin/docker" <<'EOF'
#!/usr/bin/env bash
set -euo pipefail
STATE="${MOCK_STATE:?}"
LOG="$STATE/docker.log"
printf '%s\n' "$*" >> "$LOG"

cmd="${1:-}"
shift || true

case "$cmd" in
  pull|restart|stop|rm)
    exit 0
    ;;
  inspect)
    echo healthy
    exit 0
    ;;
  logs)
    exit 0
    ;;
  compose)
    exit 0
    ;;
  exec)
    container="${1:-}"
    shift || true
    if [ "${1:-}" = "ruby" ]; then
      shift || true
      ruby_src="$*"
      if [[ "$ruby_src" == *NGINX_PROBE* ]]; then
        slot="$(grep -oE 'app-(blue|green)' "$(dirname "$STATE")/docker/nginx.conf" | head -1)"
        case "${MOCK_NGINX_PROBE:-ok}" in
          fail)
            printf 'HTTP/1.1 502\nX-Idiario-Upstream: %s\n' "$slot"
            exit 0
            ;;
          wrong-slot)
            printf 'HTTP/1.1 200\nX-Idiario-Upstream: app-blue\n'
            exit 0
            ;;
          redirect)
            printf 'HTTP/1.1 301\nX-Idiario-Upstream: %s\n' "$slot"
            exit 0
            ;;
          *)
            printf 'HTTP/1.1 200\nX-Idiario-Upstream: %s\n' "$slot"
            exit 0
            ;;
        esac
      fi
      if [ "${MOCK_CONTAINER_HTTP:-ok}" = "fail" ]; then
        exit 1
      fi
      exit 0
    fi
    if [ "${1:-}" = "nginx" ]; then
      exit 0
    fi
    if [ "${1:-}" = "grep" ]; then
      grep -oE 'app-(blue|green)' "$(dirname "$STATE")/docker/nginx.conf" | head -1
      exit 0
    fi
    if [ "${1:-}" = "sh" ]; then
      exit 1
    fi
    exit 0
    ;;
esac
exit 0
EOF

  cat > "$FIXTURE/bin/systemctl" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
  cat > "$FIXTURE/bin/sudo" <<'EOF'
#!/usr/bin/env bash
exit 0
EOF
  chmod +x "$FIXTURE/bin/docker" "$FIXTURE/bin/systemctl" "$FIXTURE/bin/sudo"
}

run_deploy() {
  local scenario_http="$1"
  local scenario_probe="$2"
  setup_fixture
  set +e
  (
    cd "$FIXTURE"
    PATH="$FIXTURE/bin:$PATH" \
    MOCK_STATE="$FIXTURE/state" \
    MOCK_CONTAINER_HTTP="$scenario_http" \
    MOCK_NGINX_PROBE="$scenario_probe" \
    HTTP_WAIT_TIMEOUT=2 \
    PROBE_ATTEMPTS=2 \
    PROBE_SLEEP=0 \
    bash docker/deploy-zero-downtime.sh newtag
  ) > "$FIXTURE/state/output.log" 2>&1
  STATUS=$?
  set -e
  OUTPUT="$(cat "$FIXTURE/state/output.log")"
  DOCKER_LOG="$(cat "$FIXTURE/state/docker.log")"
  NGINX_CONF="$(cat "$FIXTURE/docker/nginx.conf")"
}

cleanup_fixture() {
  rm -rf "$FIXTURE"
}

echo "==> HTTP do slot novo falha antes da troca"
run_deploy fail ok
assert_eq "sai com erro" "1" "$STATUS"
assert_contains "mantém blue no nginx.conf" "$NGINX_CONF" "set \$backend app-blue"
assert_contains "desliga o green" "$DOCKER_LOG" "stop app-green"
assert_not_contains "não para o blue" "$DOCKER_LOG" "stop idiario-app-blue"
cleanup_fixture

echo "==> Nginx devolve 502 depois da troca"
run_deploy ok fail
assert_eq "sai com erro" "1" "$STATUS"
assert_contains "reverte nginx.conf para blue" "$NGINX_CONF" "set \$backend app-blue"
assert_contains "desliga o green" "$DOCKER_LOG" "stop app-green"
assert_not_contains "não para o blue" "$DOCKER_LOG" "stop idiario-app-blue"
assert_contains "avisa que o novo não recebeu conexões" "$OUTPUT" "não recebeu conexões"
cleanup_fixture

echo "==> Nginx responde, mas ainda pelo slot antigo"
run_deploy ok wrong-slot
assert_eq "sai com erro" "1" "$STATUS"
assert_contains "reverte nginx.conf para blue" "$NGINX_CONF" "set \$backend app-blue"
assert_contains "desliga o green" "$DOCKER_LOG" "stop app-green"
assert_not_contains "não para o blue" "$DOCKER_LOG" "stop idiario-app-blue"
cleanup_fixture

echo "==> Troca confirmada pelo Nginx"
run_deploy ok ok
assert_eq "sai com sucesso" "0" "$STATUS"
assert_contains "nginx.conf aponta para green" "$NGINX_CONF" "set \$backend app-green"
assert_contains "para o blue depois da confirmação" "$DOCKER_LOG" "stop --time 300 idiario-app-blue"
assert_not_contains "não desliga o green no sucesso" "$DOCKER_LOG" "stop app-green"
cleanup_fixture

echo "==> Nginx devolve 301 do force_ssl pelo slot novo"
run_deploy ok redirect
assert_eq "sai com sucesso" "0" "$STATUS"
assert_contains "nginx.conf aponta para green" "$NGINX_CONF" "set \$backend app-green"
assert_contains "para o blue depois da confirmação" "$DOCKER_LOG" "stop --time 300 idiario-app-blue"
assert_not_contains "não desliga o green no sucesso" "$DOCKER_LOG" "stop app-green"
cleanup_fixture

if [ "$FAILURES" -ne 0 ]; then
  echo "$FAILURES falha(s)."
  exit 1
fi

echo "Todos os cenários passaram."
