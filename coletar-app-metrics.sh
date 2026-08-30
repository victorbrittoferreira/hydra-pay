#!/usr/bin/env bash
# coletar-app-metrics.sh — metricas de aplicacao via actuator (23/08).
# USO: coletar-app-metrics.sh <dir_saida> <compose_dir> <servico...>
#
# POR QUE EXISTE: ate 23/08 so haviam duas fontes de latencia -- o k6 (que mede
# rede + fila + servico + resposta) e o docker stats (que mede recurso, nao
# tempo). Com p95 de 30s nao dava para saber se o gateway demorou 30s
# PROCESSANDO ou se a requisicao ficou 29s numa fila ANTES de ele toca-la. A
# correcao de cada caso e oposta: mais CPU no primeiro, backpressure no segundo.
#
#   pool_esperando (hikaricp.connections.pending)
#       Zero      = o pool de 30 basta; o gargalo e o postgres.
#       Acima     = o gargalo e o POOL: o banco daria conta, mas nao ha canal.
#                   Com connection-timeout de 5s, espera longa vira FALHA.
#   http_tempo_medio_ms = tempo DENTRO do servico, sem rede nem fila do cliente.
#   http_ativas         = requisicoes em processamento simultaneo.
#
# NAO altera configuracao: o pool continua com 30 conexoes. Isto so observa.
# Intervalo de 10s (nao 5s) para nao virar instrumentacao que interfere na
# medicao -- ver ACHADOS A5.
set -u
OUT="${1:?informe o diretorio de saida}"
COMPOSE_DIR="${2:?informe o diretorio do compose}"
shift 2
SERVICOS=("$@")

echo "ts,servico,pool_ativas,pool_ociosas,pool_esperando,http_ativas,http_total,http_tempo_medio_ms,http_max_ms" > "$OUT/app.csv"

valor() {  # <servico> <metrica> <estatistica>
  docker compose -f "$COMPOSE_DIR/docker-compose.yml" exec -T "$1" \
    curl -s "http://localhost:9090/actuator/metrics/$2" 2>/dev/null \
    | grep -o "\"statistic\":\"$3\",\"value\":[0-9.E+-]*" | head -1 | cut -d: -f3
}

while true; do
  sleep 10
  TS=$(date -Is)
  for S in "${SERVICOS[@]}"; do
    A=$(valor "$S" hikaricp.connections.active VALUE)
    I=$(valor "$S" hikaricp.connections.idle VALUE)
    P=$(valor "$S" hikaricp.connections.pending VALUE)
    HA=$(valor "$S" http.server.requests.active ACTIVE_TASKS)
    HC=$(valor "$S" http.server.requests COUNT)
    HT=$(valor "$S" http.server.requests TOTAL_TIME)
    HM=$(valor "$S" http.server.requests MAX)
    MED=$(awk -v t="${HT:-0}" -v c="${HC:-0}" 'BEGIN{printf "%.2f", (c>0? t/c*1000 : 0)}')
    MAXMS=$(awk -v m="${HM:-0}" 'BEGIN{printf "%.1f", m*1000}')
    echo "$TS,$S,${A:-},${I:-},${P:-},${HA:-},${HC:-},$MED,$MAXMS" >> "$OUT/app.csv"
  done
done
