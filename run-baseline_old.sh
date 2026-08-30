#!/usr/bin/env bash
# run-baseline.sh — Run baseline PRÉ-LOCKING (captura do desvio contábil)
# USO: ./run-baseline.sh mono hydra-pay-monolith   [RATE] [DURATION]
#      ./run-baseline.sh dist hydra-pay-distributed [RATE] [DURATION]
# Pré-requisitos: docker compose v2, k6, este diretório contendo k6-baseline.js e check-contabil.sql
# IMPORTANTE: rodar ANTES de aplicar SELECT FOR UPDATE / setIfAbsent. Depois do fix, este dado deixa de existir.
set -euo pipefail

SISTEMA="${1:?uso: run-baseline.sh mono|dist <dir_do_repo> [RATE] [DURATION]}"
REPO_DIR="${2:?informe o diretório do repositório}"
RATE="${3:-800}"
DURATION="${4:-5m}"
KIT_DIR="$(cd "$(dirname "$0")" && pwd)"

case "$SISTEMA" in
  mono) URL="http://localhost:8082"; DB="hydra_monolith" ;;
  dist) URL="http://localhost:8081"; DB="hydra_distributed" ;;
  *) echo "sistema deve ser 'mono' ou 'dist'"; exit 1 ;;
esac

RUN_DIR="$KIT_DIR/runs/$(date +%Y-%m-%d-%H%M)-$SISTEMA-baseline-rate$RATE"
mkdir -p "$RUN_DIR"
cd "$REPO_DIR"

echo "== [1/7] Ambiente limpo (down -v: obrigatório, o data.sql repopula) =="
docker compose down -v --remove-orphans
docker compose up -d --build

echo "== [2/7] Aguardando saúde do sistema =="
for i in $(seq 1 60); do
  if curl -sf "$URL/actuator/health" >/dev/null 2>&1 || \
     docker compose exec -T postgres pg_isready -U hydra -d "$DB" >/dev/null 2>&1; then
    sleep 10; break
  fi
  sleep 5
  [ "$i" -eq 60 ] && { echo "sistema não subiu"; exit 1; }
done

echo "== [3/7] Manifest e snapshot contábil PRÉ =="
{ echo "sistema: $SISTEMA"; echo "url: $URL"; echo "rate: $RATE"; echo "duration: $DURATION";
  echo "inicio: $(date -Is)"; echo "commit: $(git rev-parse HEAD 2>/dev/null || echo 'sem git')";
  echo "locking: NENHUM (baseline pré-fix)"; } > "$RUN_DIR/manifest.md"
docker compose exec -T postgres psql -U hydra -d "$DB" < "$KIT_DIR/check-contabil.sql" \
  > "$RUN_DIR/contabilidade-antes.txt"

echo "== [4/7] Carga k6 (rate=$RATE, duration=$DURATION) =="
( cd "$RUN_DIR" && k6 run -e TARGET_BASE_URL="$URL" -e RATE="$RATE" -e DURATION="$DURATION" \
    "$KIT_DIR/k6-baseline.js" | tee k6-stdout.txt )

if [ "$SISTEMA" = "dist" ]; then
  echo "== [5/7] Aguardando drenagem da fila e do ledger =="
  PREV=-1
  for i in $(seq 1 120); do
    FILA=$(docker compose exec -T rabbitmq rabbitmqctl list_queues name messages --quiet 2>/dev/null \
           | awk '/hydra.payment.commands/ {print $2}')
    ATUAL=$(docker compose exec -T postgres psql -U hydra -d "$DB" -tAc "select count(*) from transactions")
    echo "$(date -Is),$FILA,$ATUAL" >> "$RUN_DIR/drenagem.csv"
    if [ "${FILA:-0}" = "0" ] && [ "$ATUAL" = "$PREV" ]; then break; fi
    PREV="$ATUAL"; sleep 10
  done
  docker compose exec -T redis redis-cli INFO stats  | grep -E "evicted_keys|keyspace" > "$RUN_DIR/redis-depois.txt" || true
  docker compose exec -T redis redis-cli INFO memory | grep -E "used_memory_human|maxmemory_human" >> "$RUN_DIR/redis-depois.txt" || true
else
  echo "== [5/7] (mono: sem fila para drenar) =="
fi

echo "== [6/7] Snapshot contábil PÓS =="
docker compose exec -T postgres psql -U hydra -d "$DB" < "$KIT_DIR/check-contabil.sql" \
  > "$RUN_DIR/contabilidade-depois.txt"
echo "fim: $(date -Is)" >> "$RUN_DIR/manifest.md"

echo "== [7/7] Pronto. Evidências em: $RUN_DIR =="
echo "-> Evidencias a arquivar: contabilidade-antes.txt, contabilidade-depois.txt, resultado.json, drenagem.csv (dist), redis-depois.txt (dist)"
