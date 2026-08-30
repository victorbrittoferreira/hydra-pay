#!/usr/bin/env bash
# coletar-pos.sh — Resgata o snapshot contábil pós-run e diagnostica os restarts.
# RODAR ANTES DE QUALQUER `docker compose down` EM QUALQUER DOS DOIS PROJETOS.
# USO: ./coletar-pos.sh mono /caminho/hydra-pay-monolith
#      ./coletar-pos.sh dist /caminho/hydra-pay-distributed
set -uo pipefail

SISTEMA="${1:?uso: coletar-pos.sh mono|dist <dir_do_repo>}"
REPO_DIR="${2:?informe o diretório do repositório}"
KIT_DIR="$(cd "$(dirname "$0")" && pwd)"
OUT="$KIT_DIR/runs/resgate-$(date +%Y-%m-%d-%H%M)-$SISTEMA"
mkdir -p "$OUT"
cd "$REPO_DIR"

case "$SISTEMA" in
  mono) DB="hydra_monolith" ;;
  dist) DB="hydra_distributed" ;;
esac

echo "== Snapshot contábil PÓS (resgate) =="
docker compose exec -T postgres psql -U hydra -d "$DB" < "$KIT_DIR/check-contabil.sql" \
  > "$OUT/contabilidade-depois-resgate.txt" 2>&1 || echo "FALHOU: postgres fora do ar ou volume destruído" | tee "$OUT/ERRO.txt"

echo "== Estado dos containers: restarts e OOM =="
{
  docker compose ps -a
  echo "---- RestartCount / OOMKilled / ExitCode ----"
  for c in $(docker compose ps -aq); do
    docker inspect --format '{{.Name}} restarts={{.RestartCount}} oom={{.State.OOMKilled}} exit={{.State.ExitCode}} status={{.State.Status}}' "$c"
  done
} > "$OUT/containers.txt" 2>&1

echo "== Últimas linhas de log de cada app (procurar OutOfMemoryError/Killed) =="
for svc in app gateway ledger notification; do
  docker compose logs --tail 60 "$svc" > "$OUT/log-$svc.txt" 2>/dev/null || true
done

if [ "$SISTEMA" = "dist" ]; then
  echo "== Fila e Redis =="
  docker compose exec -T rabbitmq rabbitmqctl list_queues name messages messages_unacknowledged --quiet \
    > "$OUT/fila.txt" 2>&1 || true
  docker compose exec -T redis redis-cli INFO stats  | grep -E "evicted_keys|expired_keys|keyspace_hits|keyspace_misses" > "$OUT/redis.txt" 2>&1 || true
  docker compose exec -T redis redis-cli INFO memory | grep -E "used_memory_human|maxmemory_human" >> "$OUT/redis.txt" 2>&1 || true
  docker compose exec -T redis redis-cli DBSIZE >> "$OUT/redis.txt" 2>&1 || true
fi

echo "== Pronto. Enviar a pasta: $OUT =="
