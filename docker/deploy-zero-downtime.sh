#!/usr/bin/env bash
#
# Deploy zero-downtime blue/green para o i-diário.
#
# Uso:
#   ./docker/deploy-zero-downtime.sh <nova-tag>
#
# O script detecta qual slot (blue ou green) está ativo, sobe o outro com a
# nova imagem, espera o Puma responder HTTP, recarrega o Nginx e só derruba o
# antigo depois que uma página pedida pelo Nginx chega no slot novo.
# Se o slot novo não receber conexões, o Nginx volta para o antigo e o novo
# é desligado.
#
# A troca de slot grava o nginx.conf no mesmo inode e manda `nginx -s reload`.
# `sed -i` + `docker restart` derruba a porta publicada por alguns segundos.
# O container antigo só recebe SIGTERM depois que os workers velhos do Nginx
# terminam os pedidos que já tinham aceitado.
# No fim, instala idiario-post-avaliations.service e religa o envio no slot novo.

set -euo pipefail

NEW_TAG="${1:?Uso: $0 <nova-tag>}"
COMPOSE_FILE="docker-compose.production.yml"
ENV_FILE=".env.production"
NGINX_CONF="docker/nginx.conf"
PROJECT_DIR="$(cd "$(dirname "$0")/.." && pwd)"

cd "$PROJECT_DIR"

COMPOSE="docker compose -f $COMPOSE_FILE --env-file $ENV_FILE"

current_upstream() {
  grep -oP 'set \$backend \Kapp-(blue|green)' "$NGINX_CONF" | head -1
}

wait_healthy() {
  local container="$1"
  local timeout="${2:-600}"
  echo "  Aguardando $container ficar saudável (timeout ${timeout}s)..."
  local elapsed=0
  while [ $elapsed -lt $timeout ]; do
    status=$(docker inspect --format='{{.State.Health.Status}}' "$container" 2>/dev/null || echo "not_found")
    case "$status" in
      healthy)
        echo "  $container está saudável!"
        return 0
        ;;
      unhealthy)
        echo "  ERRO: $container ficou unhealthy."
        docker logs --tail 30 "$container"
        return 1
        ;;
    esac
    sleep 5
    elapsed=$((elapsed + 5))
  done
  echo "  ERRO: timeout esperando $container."
  return 1
}

# A porta 3000 pode abrir antes do Rails responder. O deploy só segue
# quando a página de login volta 2xx/3xx de dentro do container novo.
# X-Forwarded-Proto evita o 301 do force_ssl, que o BusyBox trata mal.
container_http_ok() {
  local container="$1"
  docker exec "$container" ruby -rnet/http -ruri -e '
    uri = URI("http://127.0.0.1:3000/usuarios/logar")
    http = Net::HTTP.new(uri.host, uri.port)
    http.open_timeout = 5
    http.read_timeout = 10
    request = Net::HTTP::Get.new(uri.request_uri)
    request["X-Forwarded-Proto"] = "https"
    response = http.request(request)
    code = response.code.to_i
    exit(code >= 200 && code < 400 ? 0 : 1)
  ' >/dev/null 2>&1
}

wait_container_http() {
  local container="$1"
  local timeout="${2:-${HTTP_WAIT_TIMEOUT:-120}}"
  local elapsed=0
  echo "  Aguardando $container responder HTTP (timeout ${timeout}s)..."
  while [ "$elapsed" -lt "$timeout" ]; do
    if container_http_ok "$container"; then
      echo "  $container respondeu HTTP."
      return 0
    fi
    sleep 2
    elapsed=$((elapsed + 2))
  done
  echo "  ERRO: $container não respondeu HTTP."
  docker logs --tail 30 "$container" || true
  return 1
}

# Pedido real pelo Nginx. O cabeçalho X-Idiario-Upstream diz qual slot atendeu.
# O wget do Alpine segue o 301 do force_ssl para HTTPS e não mostra o cabeçalho
# nessa primeira resposta. O Ruby lê só a primeira resposta e não segue redirect.
nginx_probe_output() {
  docker exec "$NEW_CONTAINER" ruby -rnet/http -e '
    # NGINX_PROBE
    hosts = ["idiario-nginx-prod", "nginx"]
    last_error = nil
    hosts.each do |host|
      begin
        http = Net::HTTP.new(host, 80)
        http.open_timeout = 5
        http.read_timeout = 10
        request = Net::HTTP::Get.new("/usuarios/logar")
        request["X-Forwarded-Proto"] = "https"
        request["Host"] = "localhost"
        response = http.request(request)
        puts "HTTP/1.1 #{response.code}"
        puts "X-Idiario-Upstream: #{response["X-Idiario-Upstream"]}"
        exit 0
      rescue StandardError => error
        last_error = error
      end
    end
    warn(last_error ? last_error.message : "nginx probe failed")
    exit 1
  ' 2>&1 || true
}

nginx_serves_slot() {
  local slot="$1"
  local output status upstream
  output="$(nginx_probe_output)"
  status="$(printf '%s\n' "$output" | awk 'BEGIN { code = "" } $1 ~ /^HTTP\// && code == "" { code = $2 } END { print code }')"
  upstream="$(printf '%s\n' "$output" | awk 'tolower($1) == "x-idiario-upstream:" { print $2; exit }')"
  [ -n "$status" ] && [ "$status" -ge 200 ] && [ "$status" -lt 400 ] && [ "$upstream" = "$slot" ]
}

wait_nginx_serves_slot() {
  local slot="$1"
  local attempts="${PROBE_ATTEMPTS:-15}"
  local pause="${PROBE_SLEEP:-2}"
  local i=1
  echo "  Conferindo se o Nginx entrega a página pelo $slot..."
  while [ "$i" -le "$attempts" ]; do
    if nginx_serves_slot "$slot"; then
      echo "  Nginx respondeu pelo $slot."
      return 0
    fi
    sleep "$pause"
    i=$((i + 1))
  done
  echo "  ERRO: o Nginx não entregou a página pelo $slot."
  nginx_probe_output | tail -20 || true
  return 1
}

stop_new_slot() {
  echo "  Desligando $NEW_SLOT e mantendo $ACTIVE_SLOT."
  $COMPOSE $PROFILE_ARG stop "$NEW_SLOT" || true
}

rollback_to_active_slot() {
  echo "  Revertendo o Nginx para $ACTIVE_SLOT."
  write_backend "$NEW_SLOT" "$ACTIVE_SLOT" || true
  if ! reload_nginx; then
    docker restart idiario-nginx-prod || true
  fi
  stop_new_slot
}

# Grava no inode atual. `sed -i` renomeia o arquivo; o bind mount do container
# continua no inode antigo e só passa a enxergar a troca se o Nginx reiniciar.
write_backend() {
  local from="$1"
  local to="$2"
  local tmp
  tmp="$(mktemp)"
  sed "s/set \$backend ${from}/set \$backend ${to}/" "$NGINX_CONF" > "$tmp"
  if ! grep -q "set \$backend ${to}" "$tmp"; then
    echo "  ERRO: não foi possível apontar o Nginx para ${to}."
    rm -f "$tmp"
    return 1
  fi
  cat "$tmp" > "$NGINX_CONF"
  rm -f "$tmp"
}

reload_nginx() {
  docker exec idiario-nginx-prod nginx -t
  docker exec idiario-nginx-prod nginx -s reload
}

nginx_upstream_inside() {
  docker exec idiario-nginx-prod grep -o "app-\(blue\|green\)" /etc/nginx/conf.d/default.conf | head -1
}

# Workers atuais, antes do reload. No reload eles recebem SIGQUIT, fecham
# conexão ociosa e só saem quando o pedido que já estava aberto termina.
nginx_worker_pids() {
  docker exec idiario-nginx-prod sh -c '
    for cmd in /proc/[0-9]*/cmdline; do
      [ -r "$cmd" ] || continue
      pid=${cmd#/proc/}
      pid=${pid%/cmdline}
      raw=$(tr "\0" " " < "$cmd" 2>/dev/null || true)
      case "$raw" in
        "nginx: worker process"*) printf "%s\n" "$pid" ;;
      esac
    done
  '
}

nginx_worker_alive() {
  docker exec idiario-nginx-prod sh -c '
    cmd="/proc/$1/cmdline"
    [ -r "$cmd" ] || exit 1
    raw=$(tr "\0" " " < "$cmd" 2>/dev/null || true)
    case "$raw" in
      "nginx: worker process"*) exit 0 ;;
      *) exit 1 ;;
    esac
  ' sh "$1" 2>/dev/null
}

run_root() {
  if [ "$(id -u)" -eq 0 ]; then
    "$@"
  else
    sudo "$@"
  fi
}

# Instala o watcher que mata o envio quando o container morre e sobe de novo
# quando o slot ativo volta. O unit do repositório usa /var/www/idiario;
# aqui o caminho é o diretório real deste deploy.
install_post_avaliations_service() {
  local unit_src="$PROJECT_DIR/docker/idiario-post-avaliations.service"
  local unit_dst="/etc/systemd/system/idiario-post-avaliations.service"
  local watch_script="$PROJECT_DIR/script/post_avaliations_watch.sh"
  local tmp

  if ! command -v systemctl >/dev/null 2>&1; then
    echo "  AVISO: systemctl não encontrado. O watcher do envio não foi instalado."
    return 1
  fi

  if [ ! -f "$unit_src" ] || [ ! -f "$watch_script" ]; then
    echo "  AVISO: unit ou script do watcher não encontrado."
    return 1
  fi

  chmod +x "$watch_script" "$PROJECT_DIR/script/post_avaliations_start.sh" "$PROJECT_DIR/script/post_avaliations_stop.sh" || true

  tmp="$(mktemp)"
  sed "s|/var/www/idiario|${PROJECT_DIR}|g" "$unit_src" > "$tmp"

  if ! run_root cp "$tmp" "$unit_dst"; then
    rm -f "$tmp"
    echo "  AVISO: sem permissão para instalar $unit_dst."
    return 1
  fi
  rm -f "$tmp"

  if ! run_root systemctl daemon-reload \
    || ! run_root systemctl enable idiario-post-avaliations.service \
    || ! run_root systemctl restart idiario-post-avaliations.service; then
    echo "  AVISO: o unit foi copiado, mas o systemd não ativou o serviço."
    return 1
  fi

  echo "  idiario-post-avaliations.service instalado e em execução."
}

# proxy_read_timeout do nginx.conf é 300s. Passou disso, o próprio Nginx
# já encerrou o proxy; esperar mais não devolve a resposta ao cliente.
wait_old_nginx_workers() {
  local timeout="$1"
  shift
  local elapsed=0
  local alive pid

  if [ "$#" -eq 0 ]; then
    echo "  AVISO: workers antigos do Nginx não identificados."
    echo "  O Puma antigo vai concluir só o que ainda der no SIGTERM."
    return 0
  fi

  echo "  Aguardando pedidos já aceitos no slot antigo terminarem (até ${timeout}s)..."
  while [ "$elapsed" -lt "$timeout" ]; do
    alive=0
    for pid in "$@"; do
      [ -n "$pid" ] || continue
      if nginx_worker_alive "$pid"; then
        alive=1
        break
      fi
    done
    if [ "$alive" -eq 0 ]; then
      echo "  Pedidos já aceitos no slot antigo foram respondidos."
      return 0
    fi
    if [ "$elapsed" -gt 0 ] && [ $((elapsed % 15)) -eq 0 ]; then
      echo "  Ainda há pedido no slot antigo (${elapsed}s)..."
    fi
    sleep 1
    elapsed=$((elapsed + 1))
  done
  echo "  AVISO: um pedido no slot antigo passou de ${timeout}s. Seguindo com o stop."
}

if ! grep -q 'X-Idiario-Upstream' "$NGINX_CONF"; then
  echo "ERRO: $NGINX_CONF precisa do cabeçalho X-Idiario-Upstream para confirmar o slot novo."
  exit 1
fi

ACTIVE_SLOT=$(current_upstream)
if [ "$ACTIVE_SLOT" = "app-blue" ]; then
  NEW_SLOT="app-green"
  NEW_CONTAINER="idiario-app-green"
  OLD_CONTAINER="idiario-app-blue"
  PROFILE_ARG="--profile green"
else
  NEW_SLOT="app-blue"
  NEW_CONTAINER="idiario-app-blue"
  OLD_CONTAINER="idiario-app-green"
  PROFILE_ARG=""
fi

echo "==> Slot ativo: $ACTIVE_SLOT"
echo "==> Novo slot:  $NEW_SLOT (tag: $NEW_TAG)"

echo ""
echo "==> 1/5 Puxando nova imagem..."
docker pull "container-registry.br-ne1.magalu.cloud/idiario/idiario-app:${NEW_TAG}"

echo ""
echo "==> 2/5 Subindo $NEW_SLOT com tag $NEW_TAG..."
TAG="$NEW_TAG" $COMPOSE $PROFILE_ARG up -d --no-deps "$NEW_SLOT"

echo ""
echo "==> 3/5 Aguardando health check e resposta HTTP..."
if ! wait_healthy "$NEW_CONTAINER" 600; then
  echo "  FALHA! O slot novo não ficou saudável."
  stop_new_slot
  exit 1
fi
if ! wait_container_http "$NEW_CONTAINER"; then
  echo "  FALHA! O slot novo não respondeu HTTP."
  stop_new_slot
  exit 1
fi

echo ""
echo "==> 4/5 Chaveando Nginx para $NEW_SLOT (reload, sem derrubar a porta)..."
write_backend "$ACTIVE_SLOT" "$NEW_SLOT"

OLD_NGINX_WORKER_PIDS=""
INSIDE="$(nginx_upstream_inside)"
if [ "$INSIDE" != "$NEW_SLOT" ]; then
  echo "  AVISO: o container ainda vê '${INSIDE:-vazio}' (bind preso no inode antigo)."
  echo "  Reiniciando o Nginx uma vez para remontar o arquivo. Os próximos deploys só fazem reload."
  docker restart idiario-nginx-prod
  INSIDE="$(nginx_upstream_inside)"
  if [ "$INSIDE" != "$NEW_SLOT" ]; then
    echo "  ERRO: Nginx não carregou o novo config (esperado=$NEW_SLOT, atual=$INSIDE). Revertendo..."
    rollback_to_active_slot
    exit 1
  fi
else
  OLD_NGINX_WORKER_PIDS="$(nginx_worker_pids | tr '\n' ' ' || true)"
  if ! reload_nginx; then
    echo "  ERRO: reload do Nginx falhou. Revertendo..."
    rollback_to_active_slot
    exit 1
  fi
fi

if ! wait_nginx_serves_slot "$NEW_SLOT"; then
  echo "  FALHA! O slot novo não recebeu conexões pelo Nginx."
  rollback_to_active_slot
  exit 1
fi
echo "  Nginx chaveado para $NEW_SLOT."

echo ""
echo "==> 5/5 Encerrando pedidos do slot antigo ($ACTIVE_SLOT) e atualizando Sidekiq..."

wait_old_nginx_workers 310 $OLD_NGINX_WORKER_PIDS
docker stop --time 300 "$OLD_CONTAINER" && docker rm "$OLD_CONTAINER" 2>/dev/null || true

TAG="$NEW_TAG" $COMPOSE up -d --no-deps sidekiq

echo ""
echo "==> Instalando o serviço do envio automático de avaliações..."
install_post_avaliations_service \
  || echo "  AVISO: o serviço idiario-post-avaliations não ficou ativo."

echo ""
echo "==> Reiniciando envio automático de avaliações em $NEW_SLOT (asc e desc)..."
if [ -x "$PROJECT_DIR/script/post_avaliations_start.sh" ]; then
  COMPOSE_SERVICE="$NEW_SLOT" "$PROJECT_DIR/script/post_avaliations_start.sh" \
    || echo "  AVISO: o envio automático não reiniciou. Rode script/post_avaliations_start.sh."
else
  echo "  AVISO: script/post_avaliations_start.sh não encontrado."
fi

echo ""
echo "==> Deploy concluído! Ativo: $NEW_SLOT (tag: $NEW_TAG)"

# Atualiza TAG no .env.production para próximos comandos
if [ -f "$ENV_FILE" ]; then
  if grep -q "^TAG=" "$ENV_FILE"; then
    sed -i "s/^TAG=.*/TAG=${NEW_TAG}/" "$ENV_FILE"
  else
    echo "TAG=${NEW_TAG}" >> "$ENV_FILE"
  fi
  echo "==> TAG atualizada em $ENV_FILE"
fi
