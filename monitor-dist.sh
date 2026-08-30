#!/usr/bin/env bash
# Coletor server-side para o run do distribuido.
# USO: monitor-dist.sh <dir_saida>
# Para: kill $(cat <dir_saida>/.pid_*)
set -u

OUT="${1:?informe o diretorio de saida}"
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
COMPOSE_DIR="${COMPOSE_DIR:-$REPO_DIR/hydra-pay-distributed}"
mkdir -p "$OUT"

# --- 1) docker stats a cada 5s ---
echo "ts,container,cpu_pct,mem_usada,mem_limite,mem_pct,net_io,block_io" > "$OUT/stats.csv"
(
  while true; do
    TS=$(date -Is)
    docker stats --no-stream --format '{{.Name}},{{.CPUPerc}},{{.MemUsage}},{{.MemPerc}},{{.NetIO}},{{.BlockIO}}' 2>/dev/null \
      | sed "s|^|$TS,|" | sed 's| / |,|g' >> "$OUT/stats.csv"
    sleep 5
  done
) & echo $! > "$OUT/.pid_stats"

# --- 2) eventos de container (restart/OOM/exit) a cada 5s ---
echo "ts,container,status,restart_count,oom_killed,exit_code" > "$OUT/eventos.csv"
(
  while true; do
    TS=$(date -Is)
    for c in $(docker ps -a --filter "name=hydra-pay-distributed" --format '{{.Names}}' 2>/dev/null); do
      docker inspect -f "$TS,{{.Name}},{{.State.Status}},{{.RestartCount}},{{.State.OOMKilled}},{{.State.ExitCode}}" "$c" 2>/dev/null \
        | sed 's|,/|,|' >> "$OUT/eventos.csv"
    done
    sleep 5
  done
) & echo $! > "$OUT/.pid_eventos"

# --- 3) profundidade de fila a cada 5s (HTTP API, NAO rabbitmqctl) ---
# rabbitmqctl sobe uma VM Erlang por chamada e contamina a medicao.
# Intervalo 5s (nao 15s): sem CSV do k6, a fila e o principal sinal temporal.
echo "ts,fila,messages,ready,unacked,publish_rate,deliver_rate" > "$OUT/fila.csv"
(
  while true; do
    TS=$(date -Is)
    curl -s -m 4 -u guest:guest http://localhost:15672/api/queues 2>/dev/null \
      | TS="$TS" python3 -c '
import sys, json, os
ts = os.environ["TS"]
try:
    for q in json.load(sys.stdin):
        d = q.get("message_stats", {}) or {}
        print(",".join(str(x) for x in [
            ts, q.get("name",""), q.get("messages",0),
            q.get("messages_ready",0), q.get("messages_unacknowledged",0),
            (d.get("publish_details",{}) or {}).get("rate",0),
            (d.get("deliver_get_details",{}) or {}).get("rate",0),
        ]))
except Exception:
    pass
' >> "$OUT/fila.csv" 2>/dev/null
    sleep 5
  done
) & echo $! > "$OUT/.pid_fila"

# --- 3b) estado do NO do RabbitMQ a cada 5s (backlog item 0.C, 16/08) ---
# Sem isto nao da para datar o instante em que o mem_alarm liga/desliga, que e
# a relacao central do achado 0.B: o alarme bloqueia publicadores e estrangula
# o ledger, que e justamente quem drena a fila.
echo "ts,mem_used_mb,mem_limit_mb,mem_alarm,disk_free_alarm,conexoes,bloqueadas" > "$OUT/broker.csv"
(
  while true; do
    TS=$(date -Is)
    NODE=$(curl -s -m 4 -u guest:guest http://localhost:15672/api/nodes 2>/dev/null)
    CONN=$(curl -s -m 4 -u guest:guest http://localhost:15672/api/connections 2>/dev/null)
    TS="$TS" NODE="$NODE" CONN="$CONN" python3 -c '
import json, os
ts = os.environ["TS"]
try:
    n = json.loads(os.environ["NODE"])[0]
    try:
        c = json.loads(os.environ["CONN"])
    except Exception:
        c = []
    bloq = sum(1 for x in c if x.get("state") in ("blocked", "blocking"))
    print(",".join(str(x) for x in [
        ts,
        round(n.get("mem_used", 0) / 1048576, 1),
        round(n.get("mem_limit", 0) / 1048576, 1),
        n.get("mem_alarm"),
        n.get("disk_free_alarm"),
        len(c), bloq,
    ]))
except Exception:
    pass
' >> "$OUT/broker.csv" 2>/dev/null
    sleep 5
  done
) & echo $! > "$OUT/.pid_broker"

# --- 4) redis INFO a cada 30s ---
(
  while true; do
    {
      echo "=== $(date -Is) ==="
      docker compose -f "$COMPOSE_DIR/docker-compose.yml" exec -T redis redis-cli INFO stats 2>/dev/null
      docker compose -f "$COMPOSE_DIR/docker-compose.yml" exec -T redis redis-cli INFO memory 2>/dev/null | grep -E "used_memory_human|maxmemory_human|evicted"
    } >> "$OUT/redis.txt"
    sleep 30
  done
) & echo $! > "$OUT/.pid_redis"

# --- 5) CONTENCAO NO POSTGRES a cada 5s (18/08, backlog 0-ZERO) -------------
# POR QUE: o custo do T-05 (SELECT ... FOR UPDATE) estava NAO MEDIDO. Sem isto,
# rodar o perfil hot wallet significa ver a vazao cair e nao ter evidencia do
# porque. `esperando_lock` e a coluna central do experimento: e o numero de
# sessoes paradas na fila do lock de linha.
# IDENTICO no monitor-mono.sh -- assimetria de instrumentacao entre os dois
# sistemas invalidaria a comparacao (PROTOCOLO-EXPERIMENTAL.md 2.4).
# No distribuido quem contende e o LEDGER, nao o gateway: a espera de lock deve
# aparecer aqui enquanto a fila cresce, e nao como latencia do cliente (que ja
# recebeu 202). E justamente essa dissociacao que o experimento persegue.
echo "ts,ativas,esperando_lock,xact_commit,xact_rollback,deadlocks,blk_read_time,blk_write_time" > "$OUT/db.csv"
(
  while true; do
    TS=$(date -Is)
    docker compose -f "$COMPOSE_DIR/docker-compose.yml" exec -T postgres \
      psql -U hydra -d hydra_distributed -tAF, -c "
        select (select count(*) from pg_stat_activity
                 where datname = current_database() and state = 'active'),
               (select count(*) from pg_stat_activity
                 where datname = current_database() and wait_event_type = 'Lock'),
               xact_commit, xact_rollback, deadlocks,
               coalesce(blk_read_time,0), coalesce(blk_write_time,0)
        from pg_stat_database where datname = current_database();" 2>/dev/null \
      | sed "s|^|$TS,|" >> "$OUT/db.csv"
    sleep 5
  done
) & echo $! > "$OUT/.pid_db"

# --- 6) CRESCIMENTO DAS TABELAS a cada 30s (18/08) --------------------------
# Contrapartida simetrica do mesmo loop no monitor-mono.sh. Aqui a tabela
# idempotency_keys existe no schema mas NAO e usada na borda (o gateway resolve
# idempotencia no Redis, ver IdempotencyManager) -- o crescimento esperado e
# zero, e conferir isso e parte do dado.
(
  while true; do
    {
      echo "=== $(date -Is) ==="
      docker compose -f "$COMPOSE_DIR/docker-compose.yml" exec -T postgres \
        psql -U hydra -d hydra_distributed -tAF'|' -c "
          select relname, n_tup_ins, n_tup_upd, n_live_tup,
                 pg_size_pretty(pg_total_relation_size(relid))
          from pg_stat_user_tables order by relname;" 2>/dev/null
    } >> "$OUT/tabelas.txt"
    sleep 30
  done
) & echo $! > "$OUT/.pid_tabelas"

echo "coletor ativo -> $OUT"
echo "pids: $(cat "$OUT"/.pid_* | tr '\n' ' ')"

# Mantem o processo principal vivo enquanto os loops rodam. Sem isso, o
# systemd-run --collect encerra a unit assim que o script termina e mata os
# loops em background junto.
# --- 7) CPU DO HOST: frequencia e uso por TIPO de nucleo (22/08) --------------
# POR QUE ISTO EXISTE: em 22/08, apos um resume de hibernacao, o monolito caiu
# 26% (907k -> 669k) com configuracao IDENTICA. A investigacao encontrou dois
# fatores que o coletor era CEGO para registrar:
#   1) frequencia media do host caiu de 3571 para 2529 MHz, com 409 eventos de
#      package_throttle a 58 C -- limite de POTENCIA, nao termico;
#   2) esta e uma CPU HIBRIDA (CPU hibrida x86-64 de 12 threads (4 P-cores + 8 E-cores)): cpu0-3 sao P-cores (teto 4700 MHz) e
#      cpu4-11 sao E-cores (teto 3500 MHz). Medido sob carga: ~70% do trabalho
#      cai nos E-cores, que tem IPC menor alem do clock menor.
# A media simples de MHz sobre 12 threads e dominada pelos 8 E-cores, entao ela
# CONFUNDE "queda de clock" com "mudanca na distribuicao P/E". Por isso aqui se
# registra os dois tipos SEPARADAMENTE.
# Sem estas colunas, nenhum run pode se defender da critica de que a diferenca
# medida entre arquiteturas e so estado da maquina.
echo "ts,freq_p_mhz,freq_e_mhz,uso_p_pct,uso_e_pct,temp_c,throttle_pkg,throttle_core" > "$OUT/hostcpu.csv"
(
  prev_stat=$(grep -E '^cpu[0-9]+ ' /proc/stat)
  while true; do
    sleep 5
    TS=$(date -Is)
    FP=$(awk 'NR<=4{s+=$1;n++} END{if(n) printf "%.0f",s/n/1000}' \
         /sys/devices/system/cpu/cpu{0,1,2,3}/cpufreq/scaling_cur_freq 2>/dev/null)
    FE=$(cat /sys/devices/system/cpu/cpu{4,5,6,7,8,9,10,11}/cpufreq/scaling_cur_freq 2>/dev/null \
         | awk '{s+=$1;n++} END{if(n) printf "%.0f",s/n/1000}')
    cur_stat=$(grep -E '^cpu[0-9]+ ' /proc/stat)
    USO=$(paste <(echo "$prev_stat") <(echo "$cur_stat") | awk '{
      n=substr($1,4)+0
      t0=0; for(i=2;i<=11;i++) t0+=$i; i0=$5+$6
      t1=0; for(i=13;i<=22;i++) t1+=$i; i1=$16+$17
      dt=t1-t0; di=i1-i0; u=(dt>0)?100*(dt-di)/dt:0
      if(n<4){p+=u;pc++}else{e+=u;ec++}
    } END{printf "%.1f,%.1f", (pc?p/pc:0), (ec?e/ec:0)}')
    prev_stat="$cur_stat"
    TEMP=$(sensors 2>/dev/null | awk '/Package id 0/{gsub(/[^0-9.]/,"",$4); print $4; exit}')
    TP=$(cat /sys/devices/system/cpu/cpu0/thermal_throttle/package_throttle_count 2>/dev/null)
    TC=$(cat /sys/devices/system/cpu/cpu0/thermal_throttle/core_throttle_count 2>/dev/null)
    echo "$TS,${FP:-},${FE:-},${USO:-,},${TEMP:-},${TP:-},${TC:-}" >> "$OUT/hostcpu.csv"
  done
) & echo $! > "$OUT/.pid_hostcpu"

wait
