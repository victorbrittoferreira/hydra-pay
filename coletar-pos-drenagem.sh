#!/usr/bin/env bash
# coletar-pos-drenagem.sh — grava o estado FINAL do banco num arquivo do run.
# USO: coletar-pos-drenagem.sh <dir_run_servidor> <mono|dist>
#
# POR QUE EXISTE (23/08): a auditoria do historico apontou "numeros orfaos" --
# valores citados em ACHADOS-PARA-O-ARTIGO.md sem artefato que os sustentasse.
# Ela estava certa quanto a PROCEDENCIA. Os numeros vinham de consultas psql ao
# vivo, feitas APOS a drenagem completa, e nunca eram gravados em arquivo.
#
# O `tabelas.txt` do coletor NAO serve para isso: ele amostra a cada 30 s e para
# antes de a drenagem terminar, entao mostra ate 0,3% a menos. E, quando o
# coletor sobrevive ao fim do run, o arquivo fica CONTAMINADO com o estado de
# runs seguintes -- aconteceu no 23c, cujo tabelas.txt cobre 02:28 as 12:15.
#
# Este script roda UMA vez, depois da drenagem confirmada, e deixa o resultado
# em `pos-drenagem.txt` dentro do diretorio do run. Toda afirmacao sobre
# contagem final, duplicidade ou latencia ponta a ponta passa a ter fonte.
set -u
REPO_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
OUT="${1:?informe o diretorio do run}"
SIS="${2:?informe mono ou dist}"
case "$SIS" in
  mono) DIR=$REPO_DIR/hydra-pay-monolith;  DB=hydra_monolith ;;
  dist) DIR=$REPO_DIR/hydra-pay-distributed; DB=hydra_distributed ;;
  *) echo "sistema deve ser mono ou dist"; exit 1 ;;
esac
A="$OUT/pos-drenagem.txt"
{
  echo "=== coleta pos-drenagem: $(date -Is) | sistema=$SIS | db=$DB ==="
  echo
  echo "--- 1. contagem final e duplicidade (GATE) ---"
  docker compose -f "$DIR/docker-compose.yml" exec -T postgres psql -U hydra -d "$DB" -c "
    select count(*) as transacoes,
           count(distinct idempotency_key) as chaves_distintas,
           count(*) - count(distinct idempotency_key) as duplicatas
    from transactions;"
  echo "--- 2. por status ---"
  docker compose -f "$DIR/docker-compose.yml" exec -T postgres psql -U hydra -d "$DB" -c "
    select status, count(*),
           to_char(coalesce(sum(amount),0),'FM999G999G999G999D00') as soma
    from transactions group by status order by 2 desc;"
  echo "--- 3. invariante contabil (GATE) ---"
  docker compose -f "$DIR/docker-compose.yml" exec -T postgres psql -U hydra -d "$DB" -c "
    select to_char(sum(balance),'FM999G999G999G999D00') as soma_total, count(*) as contas
    from accounts;"
  echo "--- 4. partida dobrada por conta: alguma divergente? (GATE, esperado 0) ---"
  docker compose -f "$DIR/docker-compose.yml" exec -T postgres psql -U hydra -d "$DB" -c "
    select count(*) as contas_divergentes from (
      select a.id from accounts a left join ledger_entries le on le.account_id = a.id
      group by a.id, a.balance
      having a.balance <> (100000.00
        + coalesce(sum(case when le.entry_type='CREDIT' then le.amount else 0 end),0)
        - coalesce(sum(case when le.entry_type='DEBIT'  then le.amount else 0 end),0))
    ) d;"
  echo "--- 5. transacao recusada moveu dinheiro? (GATE, esperado 0) ---"
  docker compose -f "$DIR/docker-compose.yml" exec -T postgres psql -U hydra -d "$DB" -c "
    select count(*) as partidas_em_recusadas
    from transactions t join ledger_entries le on le.transaction_id = t.id
    where t.status in ('INSUFFICIENT_FUNDS','REJECTED_PUBLISH','FAILED');"
  if [ "$SIS" = "dist" ]; then
    echo "--- 6. latencia PONTA A PONTA (so o dist tem updated_at) ---"
    docker compose -f "$DIR/docker-compose.yml" exec -T postgres psql -U hydra -d "$DB" -c "
      select count(*) as n,
             round(avg(extract(epoch from (updated_at-created_at))*1000),1) as media_ms,
             round((percentile_cont(0.5)  within group (order by extract(epoch from (updated_at-created_at))*1000))::numeric,1) as p50_ms,
             round((percentile_cont(0.90) within group (order by extract(epoch from (updated_at-created_at))*1000))::numeric,1) as p90_ms,
             round((percentile_cont(0.95) within group (order by extract(epoch from (updated_at-created_at))*1000))::numeric,1) as p95_ms,
             round((percentile_cont(0.99) within group (order by extract(epoch from (updated_at-created_at))*1000))::numeric,1) as p99_ms,
             round((percentile_cont(0.999) within group (order by extract(epoch from (updated_at-created_at))*1000))::numeric,1) as p999_ms,
             round(max(extract(epoch from (updated_at-created_at))*1000),1) as max_ms
      from transactions where status='COMPLETED';"
  fi
  echo "--- 7. hot wallet: creditos e debitos por conta ---"
  docker compose -f "$DIR/docker-compose.yml" exec -T postgres psql -U hydra -d "$DB" -c "
    select substring(a.id::text,1,8) as conta, to_char(a.balance,'FM999G999G999D00') as saldo,
           count(*) filter (where le.entry_type='CREDIT') as creditos,
           count(*) filter (where le.entry_type='DEBIT')  as debitos
    from accounts a join ledger_entries le on le.account_id=a.id
    group by a.id, a.balance order by count(*) desc limit 8;"
  echo "--- 8. containers: restart e OOM ---"
  for c in $(docker compose -f "$DIR/docker-compose.yml" ps -q); do
    docker inspect --format '{{.Name}} restarts={{.RestartCount}} oom={{.State.OOMKilled}}' "$c"
  done
  if [ "$SIS" = "dist" ]; then
    echo "--- 9. redis ---"
    docker compose -f "$DIR/docker-compose.yml" exec -T redis redis-cli INFO stats 2>/dev/null | grep -E 'evicted_keys|expired_keys|keyspace_hits|keyspace_misses'
    docker compose -f "$DIR/docker-compose.yml" exec -T redis redis-cli INFO memory 2>/dev/null | grep -E 'used_memory_peak_human|maxmemory_human'
  fi
} > "$A" 2>&1
echo "gravado: $A"
