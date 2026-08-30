-- check-contabil.sql — Verificação de integridade pós-run (idêntico para mono e dist)
-- Rodar: docker compose exec -T postgres psql -U hydra -d <hydra_monolith|hydra_distributed> -f - < check-contabil.sql

\echo '=== 1. INVARIANTE GLOBAL: soma dos saldos (esperado 5000000000.00) ==='
SELECT sum(balance) AS soma_saldos,
       sum(balance) - 5000000000.00 AS desvio_brl
FROM accounts;

\echo '=== 2. TRANSAÇÕES POR STATUS ==='
SELECT status, count(*) FROM transactions GROUP BY status ORDER BY 2 DESC;

\echo '=== 3. PROCESSAMENTO DUPLICADO: mesma idempotency_key com mais de uma transaction ==='
-- Não há UNIQUE em transactions.idempotency_key: duplicatas entram sem erro.
SELECT count(*) AS chaves_duplicadas,
       coalesce(sum(cnt - 1), 0) AS transacoes_excedentes
FROM (SELECT idempotency_key, count(*) AS cnt
      FROM transactions GROUP BY idempotency_key HAVING count(*) > 1) d;

\echo '=== 4. PARTIDAS DOBRADAS: total débitos vs total créditos (esperado diff = 0) ==='
SELECT
  sum(CASE WHEN entry_type = 'DEBIT'  THEN amount ELSE 0 END) AS total_debitos,
  sum(CASE WHEN entry_type = 'CREDIT' THEN amount ELSE 0 END) AS total_creditos,
  sum(CASE WHEN entry_type = 'DEBIT'  THEN amount ELSE -amount END) AS diff
FROM ledger_entries;

\echo '=== 5. RECONCILIAÇÃO POR CONTA: saldo real vs saldo implicado pelo ledger ==='
-- Detector fino do lost update: conta cujo balance diverge de 100000 + créditos - débitos.
WITH movimento AS (
  SELECT account_id,
         sum(CASE WHEN entry_type = 'CREDIT' THEN amount ELSE -amount END) AS delta
  FROM ledger_entries GROUP BY account_id
)
SELECT count(*) AS contas_divergentes,
       coalesce(sum(a.balance - (100000.00 + coalesce(m.delta, 0))), 0) AS desvio_total_brl,
       coalesce(min(a.balance - (100000.00 + coalesce(m.delta, 0))), 0) AS pior_negativo,
       coalesce(max(a.balance - (100000.00 + coalesce(m.delta, 0))), 0) AS pior_positivo
FROM accounts a
LEFT JOIN movimento m ON m.account_id = a.id
WHERE a.balance <> 100000.00 + coalesce(m.delta, 0);

\echo '=== 6. VOLUMES ==='
SELECT (SELECT count(*) FROM transactions) AS transactions,
       (SELECT count(*) FROM ledger_entries) AS ledger_entries;

-- ===========================================================================
-- 7 e 8: acrescentados em 18/08 para o perfil de carga 'realista' (hot wallet).
-- Rodam nos dois perfis; no perfil 'uniforme' o resultado é apenas descritivo
-- (nenhuma conta é quente, então a concentração deve ser ~uniforme).
-- Ver EXPERIMENTO-CARGA-REALISTA.md.
-- ===========================================================================

\echo '=== 7. CONTAS QUENTES (faixa reservada 49996..50000 do perfil realista) ==='
-- O seq da conta é derivável do ID porque o seed usa lpad(seq, 8).
-- Esperado no perfil realista: só CRÉDITOS (a conta quente nunca é debitada),
-- e balance = 100000 + total de créditos. Divergência aqui é lost update na
-- linha mais disputada do experimento — que é exatamente onde o T-05 tem de
-- provar seu valor.
WITH q AS (
  SELECT a.id,
         substring(a.id::text, 1, 8)::int AS seq,
         a.balance,
         (SELECT count(*) FROM ledger_entries l
           WHERE l.account_id = a.id AND l.entry_type = 'CREDIT') AS creditos,
         (SELECT count(*) FROM ledger_entries l
           WHERE l.account_id = a.id AND l.entry_type = 'DEBIT') AS debitos
  FROM accounts a
  WHERE substring(a.id::text, 1, 8)::int > 49995
)
SELECT seq, balance, creditos, debitos,
       balance - (100000.00 + (creditos - debitos) * 10.00) AS desvio_brl
FROM q ORDER BY seq;

\echo '=== 8. CONCENTRAÇÃO: as 10 contas mais movimentadas ==='
-- Mede o skew efetivo que a carga produziu, sem depender da faixa reservada.
-- No perfil uniforme espera-se ~36 lançamentos por conta (2 pernas x N / 50000);
-- no realista as lojistas devem destoar por ordens de grandeza.
SELECT substring(l.account_id::text, 1, 8)::int AS seq,
       count(*) AS lancamentos
FROM ledger_entries l
GROUP BY 1 ORDER BY 2 DESC LIMIT 10;

-- ============================================================================
-- 9. DUPLICATAS DE IDEMPOTENCIA -- GATE DE INTEGRIDADE (22/08)
-- ============================================================================
-- POR QUE ISTO E GATE, e nao curiosidade: em 22/08 um run do distribuido passou
-- por TODOS os criterios anteriores -- sum(balance) exato, zero restart, zero
-- OOM, zero deadlock -- com 21.547 pagamentos DUPLICADOS e R$ 4.909.730,87
-- movidos indevidamente (ver ACHADOS A24).
--
-- Ele passa porque cada duplicata e uma transferencia VALIDA entre contas reais:
-- o dinheiro sai da conta certa e chega na conta certa. A soma global fecha. O
-- que nao fecha e a INTENCAO -- uma ordem do cliente virou duas transacoes.
--
-- CRITERIO: duplicatas = 0. Inegociavel, ao lado de sum(balance).
--
-- Tem mordida no perfil realista com REPLAY_RATIO > 0. No uniforme as chaves
-- sao unicas por construcao, entao duplicata ali indicaria outro defeito.
select count(*)                                as transacoes,
       count(distinct idempotency_key)         as chaves_distintas,
       count(*) - count(distinct idempotency_key) as duplicatas
from transactions;

-- Detalhe do prejuizo, quando houver duplicata
with dup as (
  select idempotency_key, count(*) n, sum(amount) total, min(amount) valor
  from transactions group by 1 having count(*) > 1
)
select count(*)                       as chaves_duplicadas,
       coalesce(sum(n), 0)            as transacoes_geradas,
       coalesce(sum(total - valor),0) as valor_cobrado_a_mais
from dup;

-- ============================================================================
-- 10. VALIDACAO DO PERFIL REALISTA v2 (23/08) -- contabil, financeira e intencional
-- ============================================================================
-- As mudancas de 23/08 (lojista debitada, rejeicao por saldo, retentativas
-- multiplas) precisam ser verificaveis sem depender do que o cliente reportou.
-- Cada consulta abaixo responde uma pergunta diferente.

-- 10.1 CONTABIL: a partida dobrada fecha por conta?
-- Para TODA conta: saldo_atual = 100.000 + creditos - debitos.
-- Vale mesmo com a lojista sendo debitada -- e por isso que o debito na conta
-- quente NAO atrapalha a validacao. Esperado: zero linha.
select a.id, a.balance,
       coalesce(sum(case when le.entry_type = 'CREDIT' then le.amount else 0 end),0) as creditos,
       coalesce(sum(case when le.entry_type = 'DEBIT'  then le.amount else 0 end),0) as debitos,
       a.balance - (100000.00
                    + coalesce(sum(case when le.entry_type = 'CREDIT' then le.amount else 0 end),0)
                    - coalesce(sum(case when le.entry_type = 'DEBIT'  then le.amount else 0 end),0)) as desvio
from accounts a
left join ledger_entries le on le.account_id = a.id
group by a.id, a.balance
having a.balance <> (100000.00
                     + coalesce(sum(case when le.entry_type = 'CREDIT' then le.amount else 0 end),0)
                     - coalesce(sum(case when le.entry_type = 'DEBIT'  then le.amount else 0 end),0))
limit 20;

-- 10.2 FINANCEIRA: transacao rejeitada NAO pode ter movido dinheiro.
-- Toda linha com status FAILED deve ter ZERO partidas em ledger_entries.
-- Esperado: zero linha.
select t.id, t.status, t.amount, count(le.id) as partidas
from transactions t
join ledger_entries le on le.transaction_id = t.id
where t.status = 'FAILED'
group by t.id, t.status, t.amount
limit 20;

-- 10.3 INTENCIONAL: o estimulo chegou onde deveria?
-- As contas quentes devem concentrar HOT_RATIO do fluxo, e agora aparecer nos
-- DOIS sentidos (a lojista tambem paga). Se `debitos` vier zero, o
-- HOT_DEBITO_RATIO nao teve efeito.
select substring(a.id::text, 1, 8) as conta,
       to_char(a.balance,'FM999G999G999D00') as saldo,
       count(*) filter (where le.entry_type = 'CREDIT') as n_creditos,
       count(*) filter (where le.entry_type = 'DEBIT')  as n_debitos
from accounts a join ledger_entries le on le.account_id = a.id
group by a.id, a.balance
order by count(*) desc
limit 10;

-- 10.4 INTENCIONAL: a rejeicao por saldo ocorreu, e em que proporcao?
-- ASSIMETRIA ESPERADA, e este e o ponto do experimento:
--   monolito    -> ZERO linhas FAILED. Ele valida no controller e devolve 4xx
--                  ao cliente; a transacao nem chega a ser criada.
--   distribuido -> N linhas FAILED. O gateway ja respondeu 202 e o cliente
--                  NUNCA soube da recusa; o ledger gravou FAILED em silencio.
select status, count(*),
       to_char(coalesce(sum(amount),0),'FM999G999G999G999D00') as soma
from transactions group by status order by 2 desc;

-- 10.5 CONTROLE: a invariante global sobrevive as rejeicoes.
-- Rejeicao nao move dinheiro, entao a soma tem de continuar exata.
select to_char(sum(balance),'FM999G999G999G999D00') as soma_total,
       count(*) as contas
from accounts;
