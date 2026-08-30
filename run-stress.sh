#!/usr/bin/env bash
# OBSOLETO desde a 9ª sessão (topologia de dois notebooks): use servidor-preparar.sh +
# cliente-carga.sh + servidor-coletar.sh no lugar deste. Mantido só para referência/histórico.
# run-stress.sh — Experimento de estresse (RATE alto, medir até quando aguenta).
# USO: ./run-stress.sh mono /caminho/hydra-pay-monolith   [RATE] [DURATION]
#      ./run-stress.sh dist /caminho/hydra-pay-distributed [RATE] [DURATION]
set -uo pipefail

SISTEMA="${1:?uso: run-stress.sh mono|dist <dir_do_repo> [RATE] [DURATION]}"
REPO_DIR="${2:?informe o diretório do repositório}"
RATE="${3:-1000}"
DURATION="${4:-15m}"
KIT_DIR="$(cd "$(dirname "$0")" && pwd)"

case "$SISTEMA" in
  mono) URL="http://localhost:8082"; URL_MGMT="http://localhost:9092"; DB="hydra_monolith" ;;
  dist) URL="http://localhost:8081"; URL_MGMT="http://localhost:9091"; DB="hydra_distributed" ;;
  *) echo "sistema deve ser 'mono' ou 'dist'"; exit 1 ;;
esac

RUN_DIR="$KIT_DIR/runs/$(date +%Y-%m-%d-%H%M)-$SISTEMA-stress-rate$RATE"
mkdir -p "$RUN_DIR"
cd "$REPO_DIR"

echo "== [1/5] Ambiente limpo =="
docker compose down -v --remove-orphans
docker compose up -d --build

echo "== [2/5] Aguardando saúde =="
for i in $(seq 1 60); do
  if curl -sf "$URL_MGMT/actuator/health" >/dev/null 2>&1; then sleep 10; break; fi
  sleep 5
  [ "$i" -eq 60 ] && { echo "sistema não subiu"; exit 1; }
done

{ echo "sistema: $SISTEMA"; echo "rate: $RATE"; echo "duration: $DURATION";
  echo "inicio: $(date -Is)"; echo "commit: $(git rev-parse HEAD 2>/dev/null || echo 'sem git')"; } > "$RUN_DIR/manifest.md"

# NO_CSV=1 desliga o --out csv. Motivo (02/08): no run RATE=400 o k6 escreveu 204 MB de CSV
# durante a propria medicao (52 MB a 100, 104 MB a 200 — cresce linear com a taxa), e o run
# degradou no final com o SERVIDOR ocioso (CPU < 38%, fila <= 6 msgs, zero log). Sem o CSV nao
# da para rodar o analisar-degradacao.py, entao use so para isolar se o gargalo e o gerador.
echo "== [3/5] Carga de estresse (rate=$RATE por até $DURATION) =="
if [ "${NO_CSV:-0}" = "1" ]; then
  echo "   (NO_CSV=1: sem --out csv — sem curva temporal, sem analisar-degradacao.py)"
fi
echo "no_csv: ${NO_CSV:-0}" >> "$RUN_DIR/manifest.md"
set +e
if [ "${NO_CSV:-0}" = "1" ]; then
  ( cd "$RUN_DIR" && k6 run -e TARGET_BASE_URL="$URL" -e RATE="$RATE" -e DURATION="$DURATION" \
      "$KIT_DIR/k6-stress.js" | tee k6-stdout.txt )
else
  ( cd "$RUN_DIR" && k6 run -e TARGET_BASE_URL="$URL" -e RATE="$RATE" -e DURATION="$DURATION" \
      --out csv="stress-$SISTEMA.csv" "$KIT_DIR/k6-stress.js" | tee k6-stdout.txt )
fi
K6_EXIT=$?
set -e
echo "k6_exit_code: $K6_EXIT" >> "$RUN_DIR/manifest.md"

if [ "$SISTEMA" = "dist" ]; then
  echo "== [3.5/5] MEDINDO DRENAGEM (crítico: taxa de liquidação real do ledger) =="
  echo "timestamp,fila_commands,transactions_completed" > "$RUN_DIR/drenagem.csv"
  PREV=-1; ESTAVEL=0
  for i in $(seq 1 180); do   # até 30 min de drenagem
    TS=$(date -Is)
    FILA=$(docker compose exec -T rabbitmq rabbitmqctl list_queues name messages --quiet 2>/dev/null \
           | awk '/hydra.payment.commands/ {print $2}')
    TX=$(docker compose exec -T postgres psql -U hydra -d "$DB" -tAc \
         "select count(*) from transactions where status='COMPLETED'" 2>/dev/null | tr -d ' ')
    echo "$TS,${FILA:-NA},${TX:-NA}" | tee -a "$RUN_DIR/drenagem.csv"
    if [ "${FILA:-1}" = "0" ] && [ "$TX" = "$PREV" ]; then
      ESTAVEL=$((ESTAVEL+1))
      [ "$ESTAVEL" -ge 2 ] && { echo "-> fila drenada e contagem estável"; break; }
    else
      ESTAVEL=0
    fi
    PREV="$TX"
    sleep 10
  done
fi

echo "== [4/5] Estado dos containers (restart/OOM) =="
for c in $(docker compose ps -aq); do
  docker inspect --format '{{.Name}} restarts={{.RestartCount}} oom={{.State.OOMKilled}} exit={{.State.ExitCode}}' "$c"
done > "$RUN_DIR/containers.txt" 2>&1

echo "== [5/5] Gate de sanidade contábil =="
docker compose exec -T postgres psql -U hydra -d "$DB" -tAc \
  "select sum(balance) from accounts" > "$RUN_DIR/soma-saldos.txt" 2>&1 || true
echo "esperado: 5000000000.00" >> "$RUN_DIR/soma-saldos.txt"

echo "fim: $(date -Is)" >> "$RUN_DIR/manifest.md"
echo "== Pronto: $RUN_DIR =="
echo "-> Rodar: python3 $KIT_DIR/analisar-degradacao.py $RUN_DIR/stress-$SISTEMA.csv"
[ "$SISTEMA" = "dist" ] && echo "-> IMPORTANTE: drenagem.csv contém a taxa de liquidação REAL (comparável ao mono)"
