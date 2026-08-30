#!/usr/bin/env bash
# servidor-coletar.sh — roda no notebook SERVIDOR, depois que cliente-carga.sh terminar do lado cliente.
# No distribuído, espera a fila drenar e a contagem de transactions estabilizar antes de fechar o run
# — sem isso o distribuído é medido com trabalho pela metade.
# USO: ./servidor-coletar.sh mono|dist <dir_do_repo> <rotulo>
set -euo pipefail

SISTEMA="${1:?uso: servidor-coletar.sh mono|dist <dir_do_repo> <rotulo>}"
REPO_DIR="${2:?informe o diretório do repositório}"
ROTULO="${3:?informe o mesmo rótulo usado no cliente-carga.sh}"
KIT_DIR="$(cd "$(dirname "$0")" && pwd)"

case "$SISTEMA" in
  mono) DB="hydra_monolith" ;;
  dist) DB="hydra_distributed" ;;
  *) echo "sistema deve ser 'mono' ou 'dist'"; exit 1 ;;
esac

RUN_DIR="$KIT_DIR/runs/$ROTULO-$SISTEMA-servidor"
mkdir -p "$RUN_DIR"
cd "$REPO_DIR"

if [ "$SISTEMA" = "dist" ]; then
  echo "== [1/5] Aguardando drenagem da fila e estabilização de transactions =="
  PREV=-1
  for i in $(seq 1 120); do
    FILA=$(docker compose exec -T rabbitmq rabbitmqctl list_queues name messages --quiet 2>/dev/null \
           | awk '/hydra.payment.commands/ {print $2}')
    ATUAL=$(docker compose exec -T postgres psql -U hydra -d "$DB" -tAc "select count(*) from transactions")
    echo "$(date -Is),${FILA:-0},$ATUAL" >> "$RUN_DIR/drenagem.csv"
    if [ "${FILA:-0}" = "0" ] && [ "$ATUAL" = "$PREV" ]; then break; fi
    PREV="$ATUAL"; sleep 10
  done
  docker compose exec -T redis redis-cli INFO stats  | grep -E "evicted_keys|keyspace" > "$RUN_DIR/redis-depois.txt" || true
  docker compose exec -T redis redis-cli INFO memory | grep -E "used_memory_human|maxmemory_human" >> "$RUN_DIR/redis-depois.txt" || true
else
  echo "== [1/5] (mono: sem fila para drenar) =="
fi

echo "== [2/5] Gate de sanidade contábil =="
docker compose exec -T postgres psql -U hydra -d "$DB" < "$KIT_DIR/check-contabil.sql" \
  > "$RUN_DIR/contabilidade-depois.txt"

echo "== [3/5] Estado dos containers (restart/OOM) =="
for c in $(docker compose ps -aq); do
  docker inspect --format '{{.Name}} restarts={{.RestartCount}} oom={{.State.OOMKilled}} exit={{.State.ExitCode}}' "$c"
done > "$RUN_DIR/containers.txt" 2>&1

echo "== [4/5] Logs =="
docker compose logs --tail 200 > "$RUN_DIR/logs.txt" 2>&1

{ echo "sistema: $SISTEMA"; echo "rotulo: $ROTULO";
  echo "commit: $(git rev-parse HEAD 2>/dev/null || echo 'sem git')";
  echo "coletado_em: $(date -Is)"; } > "$RUN_DIR/manifest-servidor.md"

# --- [5/5] Higiene de disco -------------------------------------------------
# Roda so DEPOIS de toda a coleta: com set -euo pipefail, chegar aqui significa
# que os passos 1-4 gravaram tudo. NO_PRUNE=1 desliga.
#
# Cada `up -d --build` gera uma imagem nova e manda a anterior para dangling
# (~400 MB por ciclo). Sem isso, ~20 ciclos enchem 8 GB. Em 16/08 havia ~30 GB
# acumulados.
#
# NAO poda volumes de proposito. `docker volume prune -a` remove volumes
# nomeados fora de uso, e o volume do Postgres e nomeado: se este script rodar
# com o ambiente derrubado, a poda apagaria o dado contabil do run — o mesmo
# risco irrecuperavel do `down -v`. Poda de volume fica manual e deliberada.
if [ "${NO_PRUNE:-0}" != "1" ]; then
  echo "== [5/5] Higiene de disco (imagens dangling + build cache) =="
  {
    echo "=== antes ==="
    docker system df
    echo
    echo "=== docker image prune -f (apenas dangling) ==="
    docker image prune -f 2>&1 || true
    echo
    echo "=== docker builder prune -f ==="
    docker builder prune -f 2>&1 || true
    echo
    echo "=== depois ==="
    docker system df
    echo
    echo "NOTA: volumes NAO foram podados (ver comentario no script)."
    docker volume ls --filter dangling=true --format 'volume orfao: {{.Name}}' 2>/dev/null || true
  } > "$RUN_DIR/limpeza-disco.txt" 2>&1
  echo "   -> $RUN_DIR/limpeza-disco.txt"
else
  echo "== [5/5] Higiene de disco PULADA (NO_PRUNE=1) =="
fi

echo "== Pronto: $RUN_DIR =="
echo "-> Junte com a pasta $ROTULO-$SISTEMA-cliente (gerada no notebook cliente) antes de enviar para análise."
