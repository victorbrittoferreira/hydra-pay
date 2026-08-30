# Experimento — perfil de carga realista (hot wallet + reenvio idempotente)

Implementado em 18/08/2026. **Ainda não executado.**
Origem: `BACKLOG.md` item 0-ZERO, levantado pelos autores em 16/08.

---

## 1. A pergunta

Até aqui os dois sistemas foram medidos num regime só: **vazão sob contenção de linha
desprezível**. O gerador sorteia duas contas uniformemente sobre 50.000, sempre com valor
fixo e sempre com chave de idempotência nova. Isso deixa três caminhos críticos do código
sem nunca executar:

| caminho | por que nunca roda no perfil uniforme |
|---|---|
| espera de lock no `FOR UPDATE` (T-05) | contenção de ~0,2% — o lock quase nunca bloqueia |
| replay de idempotência | a chave é sempre nova, o cache nunca dá hit |
| `InsufficientFundsException` | ~36 toques por conta × R$ 10 sobre saldo de R$ 100.000 (0,36% de excursão) |

O terceiro fica **fora deste experimento** (ver §9). Os dois primeiros são o objeto aqui.

**Pergunta:** as duas arquiteturas divergem quando a carga concentra fluxo numa linha
disputada e quando o cliente reenvia a mesma requisição — que é como um motor de pagamento
real é exercitado?

**Por que isso é o teste certo para esta comparação:** motores de pagamento reais concentram
fluxo em contas de lojista e liquidação. Uma linha recebe milhares de créditos por segundo e
serializa tudo. É onde o síncrono e o assíncrono *deveriam* divergir — um faz o cliente
esperar na fila do lock, o outro absorve na fila e serializa depois, com a espera invisível
para o cliente. Hoje essa diferença não aparece em nenhum número que temos.

---

## 2. O que muda e o que NÃO muda

**Muda apenas o gerador de carga.** Nenhum byte de configuração de container, JVM, pool,
broker ou banco. As correções T-00..T-07 e todo o tuning de 16-17/08 permanecem intocados.

**Os dois perfis convivem no mesmo `k6-stress.js`:**

- `PROFILE=uniforme` — **default**. Comportamento idêntico ao que produziu todos os runs
  anteriores. Preservar isso é o que mantém os runs de 16-17/08 comparáveis com os próximos.
- `PROFILE=realista` — acrescenta hot wallet e reenvio com a mesma chave.

Única diferença mensurável no perfil uniforme: o resumo passa a imprimir contadores de
desfecho. O check original foi preservado com o mesmo nome e a mesma semântica, então a taxa
de `checks` continua comparável com os runs antigos.

---

## 3. Desenho

### 3.1 Hot wallet

Uma fração `HOT_RATIO` (default 0,20) das transações credita uma de `HOT_ACCOUNTS`
(default 5) contas "lojista". A 1000 rps isso põe **200 créditos/s sobre 5 linhas — 40/s por
linha, serializados pelo lock de linha**.

A conta quente **nunca é debitada**: seu saldo só cresce, e a reconciliação por conta
(consulta 7 do `check-contabil.sql`) fica trivial de conferir. No perfil realista o sorteio
frio exclui a faixa quente, então as lojistas recebem **só** pelo caminho quente e a fração é
exata.

**Faixa reservada e declarada, não sorteada:** as `HOT_ACCOUNTS` últimas contas do seed
(49996..50000 no default).

**Por que o fim da faixa, e não o começo — isto muda o resultado.** As duas contas são
travadas em ordem determinística de UUID (menor primeiro) para evitar deadlock, igual nos
dois sistemas. Como os IDs são `lpad(seq, 8)`, uma conta quente no fim da faixa tem o maior
UUID e é **sempre a segunda trava adquirida** — seu lock é segurado pelo menor intervalo
possível. É a escolha conservadora de propósito: se a divergência entre as arquiteturas
aparecer mesmo assim, ela é da arquitetura, não um artefato da ordem de travamento que nós
mesmos escolhemos. Uma conta quente no começo da faixa seria travada primeiro e segurada
durante o segundo `findByIdForUpdate`, inflando artificialmente a serialização.

### 3.2 Reenvio com a mesma chave de idempotência

Em falha real (timeout, status 0, 5xx), **uma** retentativa com a mesma `Idempotency-Key`
após 0,5 s.

**Por que exatamente uma.** Cliente real retenta mais, mas em modelo aberto
(`constant-arrival-rate`) cada retentativa amplifica a carga justamente durante a degradação
— a taxa de chegada deixaria de ser a variável independente que controlamos. Uma retentativa
exercita o caminho sem perder o controle do experimento.

**Por que este cenário não é hipotético:** os runs de 16-17/08 produziram 8.888 (dist) e
~6.700 (mono) requisições **processadas no servidor que o cliente contou como timeout**. Num
sistema real, todo cliente desses reenvia com a mesma chave. O teste antigo criava a condição
e nunca exercitava a resposta.

**Divergência arquitetural que este caminho expõe** (achado de código, verificado em 18/08):

| | monolito | distribuído |
|---|---|---|
| quando grava `complete()` | **depois de liquidar** (`PaymentController.java:92`) | **já no aceite**, 202 (`PaymentController.java:112`) |
| resposta à retentativa em voo | `IN_PROGRESS` → **409** | **202 REPLAY** imediato, do Redis |
| onde o registro vive | tabela Postgres, **sem TTL** | Redis, `idempotency-ttl: PT10M` |

Nenhum dos dois está errado: é o comportamento correto de cada arquitetura. Mas é uma
diferença de qualidade de serviço percebida pelo cliente que **nenhum número atual mostra**.

### 3.3 Instrumentação de contenção (fora do k6)

Verificado em 18/08: **nenhum dos dois coletores media qualquer coisa de lock.** Rodar hot
wallet sem isso seria ver a vazão cair sem evidência do porquê — e o custo do T-05
continuaria "não medido", que é a lacuna que o 0-ZERO aponta.

Acrescentado **idêntico** em `monitor-mono.sh` e `monitor-dist.sh`:

- **`db.csv`**, a cada 5 s — `esperando_lock` (sessões em `wait_event_type = 'Lock'`),
  `ativas`, `xact_commit`, `xact_rollback`, `deadlocks`, `blk_read_time`, `blk_write_time`.
  `esperando_lock` é a coluna central do experimento.
- **`tabelas.txt`**, a cada 30 s — `n_tup_ins`/`n_tup_upd`/tamanho por tabela. Usa contadores
  do `pg_stat_user_tables`, não `count(*)`, que faria seq scan em ~1M linhas dentro da
  própria janela de medição.

No distribuído, quem contende é o **ledger**, não o gateway. A espera de lock deve aparecer
no `db.csv` enquanto a fila cresce, e **não** como latência do cliente — que já recebeu 202.
Essa dissociação é o resultado que o experimento persegue.

---

## 4. Gate de validade — REVISADO para este perfil

**`http_req_failed` não serve no perfil realista.** No perfil realista o sistema passa a
responder 409 (`IN_PROGRESS`) e 503 (`BACKLOG_FULL`) por estar **certo**, não por estar
quebrado. O gate antigo reprovaria um run em que o sistema se comportou exatamente como
deveria.

O `k6-stress.js` classifica cada desfecho:

| contador | significado | conta como falha? |
|---|---|---|
| `outcome_aceito` | 200/201/202 de primeira | não |
| `outcome_replay` | 2xx na retentativa — a idempotência funcionou | não |
| `outcome_in_progress` | 409 `IDEMPOTENCY_IN_PROGRESS` | não |
| `outcome_conflito` | 409 `IDEMPOTENCY_CONFLICT` | **não deveria ocorrer** — investigar |
| `outcome_rejeitado` | 4xx de negócio | não |
| `outcome_backlog_full` | 503 `BACKLOG_FULL` (backpressure do dist) | não |
| `outcome_falha` | timeout / status 0 / 5xx **que persiste após a retentativa** | **sim** |

**Gate do perfil realista** — um run só é válido se:

1. zero restart e zero `OutOfMemoryError` nos logs;
2. `outcome_falha` < 1% das iterações (**não** `http_req_failed`);
3. `deadlocks` = 0 em `db.csv` — a ordem de travamento determinística tem de segurar sob
   contenção real. **Deadlock aqui é resultado do experimento, não ruído: registrar, não
   remediar durante o run;**
4. `sum(balance)` = 5.000.000.000,00 exato;
5. consulta 7 do `check-contabil.sql` com desvio zero nas contas quentes;
6. no distribuído, fila drenada e contagem de `transactions` estabilizada antes do snapshot.

`dropped_iterations` **deixa de ser critério de invalidez** neste perfil e passa a ser dado
reportado: as retentativas ocupam o mesmo VU por mais tempo e consomem do mesmo orçamento de
`maxVUs`, que foi mantido deliberadamente igual entre os perfis (mudá-lo introduziria uma
segunda variável entre eles).

---

## 5. Como rodar

Protocolo normal do PROTOCOLO-EXPERIMENTAL.md §4, com o `PROFILE` acrescentado. **Commitar antes de medir** —
o manifesto grava `git rev-parse HEAD`.

**No servidor**, antes de cada run:
```bash
cd $REPO_DIR/hydra-pay-<sistema>
docker compose down -v --remove-orphans && docker compose up -d --build
# aguardar healthcheck + 10s

systemd-run --user --unit=hydra-monitor --collect \
  $REPO_DIR/monitor-<dist|mono>.sh "$OUT"
systemctl --user is-active hydra-monitor.service   # tem que dizer "active"
```

**No cliente:**
```bash
NO_CSV=1 PROFILE=realista ./cliente-carga.sh dist 10.0.0.1 stress 1000 15m real-dist
NO_CSV=1 PROFILE=realista ./cliente-carga.sh mono 10.0.0.1 stress 1000 15m real-mono
```

**No servidor**, depois que a fila drenar:
```bash
systemctl --user stop hydra-monitor.service
./servidor-coletar.sh <dist|mono> $REPO_DIR/hydra-pay-<sistema> <rotulo>
```

### Ordem recomendada e custo

**+2 runs**, um par mono/dist a **uma taxa só** (1000 rps, a mesma dos melhores runs) — não
uma escada nova. Assim o perfil é a única variável em relação aos runs de 16-17/08, e o
regime uniforme continua reportável como o segundo ponto de comparação em vez de ser
descartado.

Antes do primeiro run realista do distribuído, **executar o rebuild pendente**: a realocação
de memória do commit `331fd5c` está no compose mas não nos containers.

---

## 6. O que coletar

Além do pacote de sempre (`manifest.md`, `k6-stdout.txt`, `resultado-stress.json`,
`containers.txt`, `soma-saldos.txt`, `stats.csv`, `eventos.csv`):

| arquivo | onde | o que responde |
|---|---|---|
| `db.csv` | ambos | quanto se esperou por lock, e se houve deadlock |
| `tabelas.txt` | ambos | crescimento da tabela de idempotência (mono) vs zero (dist) |
| `fila.csv`, `broker.csv` | só dist | se a contenção do ledger virou fila em vez de latência |
| `redis.txt` | só dist | hit rate — prova de que o replay realmente foi exercitado |
| desfechos no `k6-stdout.txt` | cliente | a divergência de resposta à retentativa |

Do resumo do k6, o par que interessa é `duracao_hot` vs `duracao_cold` — a latência do
caminho quente contra a do frio, **no mesmo run**. É o controle interno do experimento: o
caminho frio é a testemunha.

---

## 7. Hipóteses a confirmar ou refutar

Escritas antes do run, de propósito, para que o resultado possa contrariá-las. **Nenhum
número aqui é medido — são previsões qualitativas.**

1. `esperando_lock` sobe visivelmente nos dois sistemas, e `duracao_hot` descola de
   `duracao_cold`.
2. No monolito a espera aparece **como latência do cliente** (o cliente segura a conexão até
   o commit). No distribuído aparece **como profundidade de fila**, com a latência do cliente
   quase inalterada — ele já recebeu 202.
3. A retentativa é respondida de formas diferentes: `outcome_replay` alto no dist,
   `outcome_in_progress` alto no mono.
4. O distribuído chega ao alarme de memória do broker **mais cedo** que no perfil uniforme,
   porque o ledger drena mais devagar sob contenção.

Se a hipótese 1 não se confirmar, `HOT_RATIO`/`HOT_ACCOUNTS` estão frouxos demais e o run
seguinte concentra mais — **isso é calibração do estímulo, não ajuste do resultado**, e
precisa ser registrado como run de calibração descartado, não como medição.

---

## 8. Limitações declaradas

1. **A ordem de travamento favorece a conta quente** (§3.1). Conservador, mas é uma escolha
   nossa e vai declarada.
2. **Uma retentativa só**, com backoff fixo de 0,5 s. Cliente real tem backoff exponencial e
   mais tentativas.
3. **Valor fixo de R$ 10,00** e sem caminho de rejeição — ver §9.
4. **`NO_CSV=1`** acima de 400 rps: sem série temporal do cliente, a curva vem do coletor
   server-side.
5. `HOT_RATIO` e `HOT_ACCOUNTS` são escolhas nossas: o mecanismo de contenção é real, o ponto
   onde ele aperta é consequência dos parâmetros.
6. **Assimetria de registro na rejeição** (§9) não aparece aqui porque não há rejeição — mas
   aparece assim que houver.

---

## 9. Fora do escopo, com desenho pronto

Distribuição de valores e coorte de rejeição (`INSUFFICIENT_FUNDS`) ficaram para depois do
TCC, por decisão dos autores em 18/08. O desenho correto — **coorte de saldo zero que nunca
recebe crédito**, e não "contas com saldo baixo" — está em `BACKLOG.md` item **0-ZERO-B**,
junto com a razão pela qual a versão ingênua tornaria a taxa de rejeição uma variável
*dependente do sistema sob teste*, e com a assimetria de registro de falha entre mono e dist
que esse caminho cobra.

---

## 10. O que este experimento continua NÃO provando

Mesmo com o perfil realista, permanece verdade que o experimento **não** caracteriza:

- comportamento sob rejeição de negócio (§9);
- escalabilidade horizontal — nenhum serviço tem réplica, e o argumento a favor de
  arquitetura distribuída depende justamente de poder escalar (trabalho futuro);
- durabilidade sob falha (nenhum run derrubou nó de propósito);
- mix de operações — só existe `POST /payment`, sem leitura de saldo ou extrato, que em
  tráfego real costuma ser a maioria das requisições.
