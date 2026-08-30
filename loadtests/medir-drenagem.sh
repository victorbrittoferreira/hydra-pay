#!/usr/bin/env bash
# =============================================================================
#  Hydra — medição de drenagem de fila e liquidação efetiva
# =============================================================================
#
#  POR QUE ISTO EXISTE
#
#  O gateway distribuído responde 202 Accepted após o ack do broker, não após
#  a liquidação no ledger. Logo, a "vazão" medida pelo k6 no cenário
#  distribuído é TAXA DE INGESTÃO, não taxa de liquidação.
#
#  Sem esta medição, o artigo não consegue distinguir entre:
#     (a) "o distribuído é mais rápido"           -> tese válida
#     (b) "o distribuído adia trabalho para depois" -> tese inválida
#
#  Duas grandezas resolvem a ambiguidade:
#     - profundidade da fila ao longo do teste;
#     - tempo de drenagem: intervalo entre o fim da carga e a fila zerar.
#
#  No monolito não há fila: a liquidação é síncrona. Rode este script apenas
#  no cenário distribuído; para o monolito, a vazão do k6 já é liquidação.
#
# -----------------------------------------------------------------------------
#  USO
#
#    Terminal 1:  ./medir-drenagem.sh monitorar     # antes de iniciar o k6
#    Terminal 2:  SYSTEM=distribuido RATE=1000 k6 run hydra-payment-k6.js
#    Terminal 1:  Ctrl-C ao ver a fila zerar; leia o resumo.
#
#    Alternativa em um passo (mede antes/depois sem série temporal):
#    ./medir-drenagem.sh drenar
# =============================================================================

set -uo pipefail

RABBIT_CONTAINER="${RABBIT_CONTAINER:-hydra-pay-distributed-rabbitmq-1}"
PG_CONTAINER="${PG_CONTAINER:-hydra-pay-distributed-postgres-1}"
PG_USER="${PG_USER:-hydra}"
PG_DB="${PG_DB:-hydra_distributed}"
QUEUE="${QUEUE:-hydra.payment.commands}"

# AJUSTE ESTE VALOR para o nome real da tabela do livro-razão no seu schema.
LEDGER_TABLE="${LEDGER_TABLE:-transactions}"

INTERVAL="${INTERVAL:-2}"
OUT="${OUT:-drenagem-$(date +%Y%m%d-%H%M%S).csv}"

queue_depth() {
  docker exec "$RABBIT_CONTAINER" \
    rabbitmqctl list_queues --quiet --no-table-headers name messages 2>/dev/null \
    | awk -v q="$QUEUE" '$1 == q {print $2}'
}

ledger_count() {
  docker exec "$PG_CONTAINER" \
    psql -U "$PG_USER" -d "$PG_DB" -tAc "SELECT count(*) FROM ${LEDGER_TABLE};" 2>/dev/null \
    | tr -d '[:space:]'
}

monitorar() {
  echo "timestamp,epoch,fila_mensagens,ledger_registros" | tee "$OUT"
  echo "Monitorando a cada ${INTERVAL}s. Ctrl-C para encerrar." >&2
  echo "Arquivo: $OUT" >&2

  local zero_desde=""
  while true; do
    local d c now
    d="$(queue_depth)"; d="${d:-n/d}"
    c="$(ledger_count)"; c="${c:-n/d}"
    now="$(date +%s)"
    echo "$(date -Iseconds),${now},${d},${c}" | tee -a "$OUT"

    if [[ "$d" == "0" ]]; then
      if [[ -z "$zero_desde" ]]; then
        zero_desde="$now"
        echo ">>> Fila zerada em $(date -Iseconds)" >&2
      fi
    else
      zero_desde=""
    fi
    sleep "$INTERVAL"
  done
}

# Mede a drenagem residual: chame LOGO APÓS o k6 terminar.
drenar() {
  local inicio fim fila_inicial ledger_inicial ledger_final
  inicio="$(date +%s)"
  fila_inicial="$(queue_depth)"
  ledger_inicial="$(ledger_count)"

  echo "Início da drenagem : $(date -Iseconds)"
  echo "Fila no instante 0 : ${fila_inicial:-n/d} mensagens"
  echo "Ledger no instante 0: ${ledger_inicial:-n/d} registros"
  echo

  while true; do
    local d
    d="$(queue_depth)"
    printf '\r  fila: %-10s decorrido: %ss   ' "${d:-n/d}" "$(( $(date +%s) - inicio ))"
    [[ "$d" == "0" ]] && break
    sleep "$INTERVAL"
  done

  fim="$(date +%s)"
  ledger_final="$(ledger_count)"
  echo
  echo

  local elapsed=$(( fim - inicio ))
  echo "======================================================================"
  echo " DRENAGEM RESIDUAL"
  echo "======================================================================"
  echo " Backlog no fim da carga ....: ${fila_inicial:-n/d} mensagens"
  echo " Tempo até a fila zerar .....: ${elapsed}s"
  echo " Registros liquidados depois.: $(( ${ledger_final:-0} - ${ledger_inicial:-0} ))"
  if [[ "$elapsed" -gt 0 && -n "${fila_inicial:-}" && "$fila_inicial" != "n/d" ]]; then
    echo " Taxa de liquidação residual : $(( fila_inicial / elapsed )) msg/s"
  fi
  echo "----------------------------------------------------------------------"
  echo " Interpretação:"
  echo "  - backlog ~0 e drenagem ~0s  -> o ledger acompanhou a ingestão;"
  echo "                                  a vazão do k6 É vazão de liquidação."
  echo "  - backlog alto               -> a vazão do k6 é INGESTÃO. Reporte as"
  echo "                                  duas grandezas separadamente e use a"
  echo "                                  taxa de liquidação como capacidade."
  echo "======================================================================"
}

# Conferência de integridade contábil: em um livro-razão de partidas dobradas,
# a soma dos lançamentos deve fechar em zero. Rode ao fim de cada experimento.
conferir() {
  echo "Total de registros no ledger:"
  docker exec "$PG_CONTAINER" psql -U "$PG_USER" -d "$PG_DB" \
    -c "SELECT count(*) AS registros FROM ${LEDGER_TABLE};"
  echo
  echo "Ajuste a query abaixo ao seu schema para validar o fechamento contábil:"
  echo "  SELECT sum(amount) FROM ${LEDGER_TABLE};   -- deve ser 0 em partidas dobradas"
}

case "${1:-}" in
  monitorar) monitorar ;;
  drenar)    drenar ;;
  conferir)  conferir ;;
  *)
    echo "uso: $0 {monitorar|drenar|conferir}"
    echo
    echo "  monitorar  série temporal de fila e ledger (rode durante o teste)"
    echo "  drenar     mede o backlog residual (rode logo após o k6 terminar)"
    echo "  conferir   checagem de integridade do livro-razão"
    exit 1
    ;;
esac
