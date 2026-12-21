#!/usr/bin/env bash
#
# Mostra o tamanho das filas do Sidekiq em produção.
#
# Uso:
#   ./docker/sidekiq-queues.sh
#
# Variáveis opcionais:
#   SIDEKIQ_CONTAINER  padrão: idiario-sidekiq-prod

set -euo pipefail

SIDEKIQ_CONTAINER="${SIDEKIQ_CONTAINER:-idiario-sidekiq-prod}"

if ! docker ps --format '{{.Names}}' | grep -qx "$SIDEKIQ_CONTAINER"; then
  echo "Container ${SIDEKIQ_CONTAINER} não está em execução." >&2
  exit 1
fi

echo "$(date '+%Y-%m-%d %H:%M:%S') filas do Sidekiq (${SIDEKIQ_CONTAINER})"

docker exec "$SIDEKIQ_CONTAINER" bundle exec rails runner '
queues = %w[
  critical
  exam_posting
  exam_posting_1
  exam_posting_2
  synchronizer
  synchronizer_enqueue_next_job
  default
  low
]

total = 0
queues.each do |name|
  size = Sidekiq::Queue.new(name).size
  total += size
  puts format("%-32s %d", "#{name}:", size)
end

retry_size = Sidekiq::RetrySet.new.size
scheduled_size = Sidekiq::ScheduledSet.new.size
busy = Sidekiq::Workers.new.size
process = Sidekiq::ProcessSet.new.first
concurrency = process ? process["concurrency"] : "?"

puts format("%-32s %d", "retry:", retry_size)
puts format("%-32s %d", "scheduled:", scheduled_size)
puts format("%-32s %d", "total:", total)
puts format("%-32s %d", "busy:", busy)
puts format("%-32s %s", "concurrency:", concurrency)
'
