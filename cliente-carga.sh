#!/usr/bin/env bash
# cliente-carga.sh — roda no notebook CLIENTE (gerador de carga), contra o servidor remoto.
# Elimina o confound de k6 competindo por CPU com os containers sob teste.
#
# Pré-requisito: copiar para este notebook, no mesmo diretório deste script,
# k6-baseline.js e k6-stress.js (do kit no notebook servidor).
#
# USO: ./cliente-carga.sh mono|dist <IP_SERVIDOR> stress|baseline [RATE] [DURATION] [rotulo]
#
# Variaveis de ambiente:
#   NO_CSV=1        desliga o --out csv (obrigatorio acima de 400 rps)
#   PROFILE=        uniforme (default) | realista   -- so tem efeito em 'stress'
#   HOT_ACCOUNTS=   contas lojista no perfil realista (default 3, era 5 ate 23/08)
#   HOT_RATIO=      fracao das transacoes que envolve uma lojista (default 0.30)
#   HOT_DEBITO_RATIO= fracao das quentes em que a lojista e DEBITADA (default 0.35)
#   REJEITA_RATIO=  fracao que pede valor alem do saldo (default 0, ver A27)
#   RETRY_MAX=      retentativas apos falha real (default 3)
#
# Exemplo do perfil realista:
#   NO_CSV=1 PROFILE=realista ./cliente-carga.sh dist 10.0.0.1 stress 1000 15m real-dist
set -euo pipefail

SISTEMA="${1:?uso: cliente-carga.sh mono|dist <IP_SERVIDOR> stress|baseline [RATE] [DURATION] [rotulo]}"
IP_SERVIDOR="${2:?informe o IP do notebook servidor}"
MODO="${3:?informe stress ou baseline}"
KIT_DIR="$(cd "$(dirname "$0")" && pwd)"

# PORTA = trafego da aplicacao; MGMT = actuator, em connector proprio (02/08).
# A carga vai para PORTA; o teste de conectividade usa MGMT, que nao compete por
# slot de conexao com a propria carga.
case "$SISTEMA" in
  mono) PORTA=8082; MGMT=9092 ;;
  dist) PORTA=8081; MGMT=9091 ;;
  *) echo "sistema deve ser 'mono' ou 'dist'"; exit 1 ;;
esac

case "$MODO" in
  stress)   RATE="${4:-1000}"; DURATION="${5:-15m}"; SCRIPT="$KIT_DIR/k6-stress.js" ;;
  baseline) RATE="${4:-100}";  DURATION="${5:-5m}";  SCRIPT="$KIT_DIR/k6-baseline.js" ;;
  *) echo "modo deve ser 'stress' ou 'baseline'"; exit 1 ;;
esac

if [ ! -f "$SCRIPT" ]; then
  echo "ERRO: $SCRIPT não encontrado. Copie k6-baseline.js e k6-stress.js para este diretório."
  exit 1
fi

ROTULO="${6:-$(date +%Y-%m-%d-%H%M)}"

# PROFILE (18/08, backlog 0-ZERO): 'uniforme' e o default e mantem o
# comportamento identico ao de todos os runs anteriores; 'realista' liga hot
# wallet + reenvio com a mesma chave de idempotencia.
# Ver EXPERIMENTO-CARGA-REALISTA.md.
PROFILE="${PROFILE:-uniforme}"
# 23/08: defaults alinhados ao k6-stress.js. Antes o shell tinha os proprios
# (5 / 0.2) e SOBRESCREVIA os do script -- o hot wallet reforcado nao pegava.
HOT_ACCOUNTS="${HOT_ACCOUNTS:-3}"
HOT_RATIO="${HOT_RATIO:-0.30}"

URL="http://$IP_SERVIDOR:$PORTA"
URL_MGMT="http://$IP_SERVIDOR:$MGMT"
# RUNS_BASE permite separar o diretorio de saida do diretorio dos scripts.
# No notebook cliente o kit vive em ~/hydra-pay-tests/scripts e os resultados em
# ~/hydra-pay-tests/results; sem isto a saida cairia dentro de scripts/.
RUNS_BASE="${RUNS_BASE:-$KIT_DIR/runs}"
RUN_DIR="$RUNS_BASE/$ROTULO-$SISTEMA-cliente"
mkdir -p "$RUN_DIR"

echo "== [1/3] Testando conectividade com o servidor =="
if ! curl -sf "$URL_MGMT/actuator/health" >/dev/null 2>&1; then
  echo "ERRO: não foi possível alcançar $URL_MGMT/actuator/health"
  echo "Confira IP, porta e firewall — isso não é um bug do sistema sob teste."
  exit 1
fi
echo "OK: $URL respondeu."

{ echo "sistema: $SISTEMA"; echo "url: $URL"; echo "modo: $MODO"; echo "rate: $RATE";
  echo "duration: $DURATION"; echo "rotulo: $ROTULO"; echo "inicio: $(date -Is)";
  echo "profile: $PROFILE";
  if [ "$PROFILE" = "realista" ]; then
    echo "hot_accounts: $HOT_ACCOUNTS"; echo "hot_ratio: $HOT_RATIO"; echo "retry: 1";
  fi
  echo "nota: commit do repo deve ser conferido no notebook SERVIDOR, não neste cliente"; } \
  > "$RUN_DIR/manifest.md"

# NO_CSV=1 desliga o --out csv. Motivo (02/08): no run RATE=400 o k6 escreveu 204 MB de CSV
# durante a propria medicao (52 MB a 100, 104 MB a 200 — cresce linear com a taxa), e o run
# degradou no final com o SERVIDOR ocioso (CPU < 38%, fila <= 6 msgs, zero log). Sem o CSV nao
# da para rodar o analisar-degradacao.py, entao use so para isolar se o gargalo e o gerador.
echo "== [2/3] Carga k6 ($MODO, rate=$RATE, duration=$DURATION) contra $URL =="
if [ "${NO_CSV:-0}" = "1" ]; then
  echo "   (NO_CSV=1: sem --out csv — sem curva temporal, sem analisar-degradacao.py)"
fi
echo "no_csv: ${NO_CSV:-0}" >> "$RUN_DIR/manifest.md"
set +e
K6_ENV=( -e TARGET_BASE_URL="$URL" -e RATE="$RATE" -e DURATION="$DURATION" )
# HTTP_TIMEOUT: repassado sempre; default do script e 30s (ver k6-stress.js).
K6_ENV+=( -e HTTP_TIMEOUT="${HTTP_TIMEOUT:-30s}" )
if [ "$MODO" = "stress" ]; then
  K6_ENV+=( -e PROFILE="$PROFILE" -e HOT_ACCOUNTS="$HOT_ACCOUNTS" -e HOT_RATIO="$HOT_RATIO" )
  # 0-ZERO-K (22/08): reenvio de requisicoes ACEITAS. Default 0 = desligado,
  # entao runs sem estas variaveis ficam identicos a toda a serie anterior.
  K6_ENV+=( -e REPLAY_RATIO="${REPLAY_RATIO:-0}" -e REPLAY_AGE="${REPLAY_AGE:-3}" )
  # 23/08: hot wallet reforcado, lojista debitada, rejeicao por saldo e
  # retentativas multiplas. Defaults do script mantem o comportamento anterior
  # onde nao forem passados. Ver k6-stress.js.
  K6_ENV+=( -e HOT_DEBITO_RATIO="${HOT_DEBITO_RATIO:-0.35}" )
  K6_ENV+=( -e RETRY_MAX="${RETRY_MAX:-3}" )
  K6_ENV+=( -e REJEITA_RATIO="${REJEITA_RATIO:-0}" -e REJEITA_VALOR="${REJEITA_VALOR:-9999999.00}" )
  K6_ENV+=( -e VALOR_MODO="${VALOR_MODO:-fixo}" )
fi

# DASHBOARD=1 liga o painel web do k6 (http://127.0.0.1:5665 NESTE notebook,
# enquanto o run estiver rodando) e exporta um relatorio HTML ao final.
#
# ARMADILHA, medida em 19/08 -- LEIA ANTES DE LIGAR ISTO.
#
# A causa exata foi ISOLADA em 19/08 (segunda medicao). NAO e o painel por si:
# e um BROWSER CONECTADO no momento em que o teste termina. O k6 so encerra
# depois de fechar o servidor do painel, e uma conexao viva no stream de
# eventos (/events) o mantem de pe indefinidamente. Enquanto ele estiver de pe,
# handleSummary() NUNCA roda.
#
#   sem browser conectado : exit=0,   sumario gravado
#   com conexao segurada  : exit=124 (travou), SEM sumario
#
# (reproduzido com script trivial de 8s + `curl -sN .../events` segurando a
#  conexao; ambos os casos idenditos fora isso)
#
# Se voce matar o processo (SIGINT/SIGTERM) para destravar, o k6 aborta SEM
# emitir o resumo: perdem-se resultado-stress.json e TODOS os contadores de
# desfecho (outcome_*, retentativas, duracao_hot x duracao_cold). O
# dashboard-report.html exportado NAO contem as metricas customizadas -- foi
# conferido, nao adianta contar com ele para recuperar.
# Aconteceu no run realista de 19/08: a contabilidade do servidor sobreviveu,
# mas a medicao do lado do cliente foi perdida inteira.
#
# REGRA PRATICA: pode assistir ao vivo, mas FECHE A ABA antes de o teste
# terminar. A duracao e fixa e conhecida, entao da para fechar com folga. Em
# run de medicao sem ninguem de olho no relogio, DASHBOARD=0.
# O relatorio HTML (K6_WEB_DASHBOARD_EXPORT) e gravado no fim de qualquer forma
# e pode ser aberto DEPOIS, sem risco nenhum -- mesmos graficos, sem ser ao vivo.
# (Em teste curto ele e pulado: "report generation was skipped, not enough data".)
#
# ATENCAO -- isto e um OUTPUT do k6, e outputs ja contaminaram medicao neste
# projeto: com `--out csv` a partir de RATE=400 o k6 escrevia centenas de MB
# durante a propria medicao e o run degradava com o SERVIDOR OCIOSO (2,30% de
# falha viraram 0,00% so removendo o output, com o sistema identico).
# O dashboard e mais leve que o CSV -- agrega em memoria em vez de gravar uma
# linha por amostra -- mas NAO e de graca. Runs com DASHBOARD=1 devem ser
# comparados entre si, e o campo fica gravado no manifesto para nao restar
# duvida depois sobre qual run teve painel ligado.
if [ "${DASHBOARD:-0}" = "1" ]; then
  K6_ENV+=( --out web-dashboard )
  export K6_WEB_DASHBOARD_EXPORT="$RUN_DIR/dashboard-report.html"
  echo "   (DASHBOARD=1: painel em http://127.0.0.1:5665 enquanto o run rodar)"
fi
echo "dashboard: ${DASHBOARD:-0}" >> "$RUN_DIR/manifest.md"
echo "http_timeout: ${HTTP_TIMEOUT:-30s}" >> "$RUN_DIR/manifest.md"
echo "replay_ratio: ${REPLAY_RATIO:-0}" >> "$RUN_DIR/manifest.md"
echo "replay_age: ${REPLAY_AGE:-3}" >> "$RUN_DIR/manifest.md"
echo "valor_modo: ${VALOR_MODO:-fixo}" >> "$RUN_DIR/manifest.md"
echo "hot_debito_ratio: ${HOT_DEBITO_RATIO:-0.35}" >> "$RUN_DIR/manifest.md"
echo "retry_max: ${RETRY_MAX:-3}" >> "$RUN_DIR/manifest.md"
echo "rejeita_ratio: ${REJEITA_RATIO:-0}" >> "$RUN_DIR/manifest.md"

if [ "$MODO" = "stress" ] && [ "${NO_CSV:-0}" != "1" ]; then
  ( cd "$RUN_DIR" && k6 run "${K6_ENV[@]}" \
      --out csv="stress-$SISTEMA.csv" "$SCRIPT" | tee k6-stdout.txt )
else
  ( cd "$RUN_DIR" && k6 run "${K6_ENV[@]}" "$SCRIPT" | tee k6-stdout.txt )
fi
K6_EXIT=$?
set -e
echo "k6_exit_code: $K6_EXIT" >> "$RUN_DIR/manifest.md"
echo "fim: $(date -Is)" >> "$RUN_DIR/manifest.md"

echo "== [3/3] Pronto: $RUN_DIR =="
echo "-> Agora, no notebook SERVIDOR, rode: ./servidor-coletar.sh $SISTEMA <dir_repo> $ROTULO"
echo "-> Depois junte esta pasta com a pasta $ROTULO-$SISTEMA-servidor do lado do servidor."
