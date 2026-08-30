# Protocolo experimental — Hydra Pay

> Fonte de verdade operacional do experimento: escopo, regras de execução, protocolo de run
> e critérios de validade. `ANALISE_HYDRA_PAY_DISTRIBUTED.md` continua válido como registro
> histórico da arquitetura ADR-003→ADR-004, mas suas recomendações e números estão
> superados. **Em conflito, este arquivo vence.**
>
> Estado descrito: **01/08/2026**, após o experimento de estresse RATE=1000 em máquina
> única. Os runs que sustentam o artigo são posteriores (bateria v4, 23/08, em dois
> computadores) — ver `runs/` e `ACHADOS-PARA-O-ARTIGO.md`. As seções 3.5 e 3.6 abaixo
> ficaram como registro do processo, não como resultado final.
>
> **Os demais documentos citam este arquivo por número de seção** (`§2.4`, `§4`, `regra 4`).
> A numeração é estável: não renumerar.

---

## 1. O que é este projeto

Trabalho de conclusão de curso em formato artigo comparando duas arquiteturas do mesmo
motor de pagamentos:

- `hydra-pay-monolith` — síncrono, um container de aplicação + Postgres. Porta host **8082**.
- `hydra-pay-distributed` — assíncrono, gateway + ledger + notification + Postgres +
  RabbitMQ + Redis. Porta host **8081**.

Mesma base de código; a arquitetura deve ser a **única** variável relevante.
Base de dados: 50.000 contas × R$ 100.000,00 → invariante `sum(balance) = 5.000.000.000,00`.

**Critério de sucesso do artigo:** toda afirmação rastreável a um experimento reproduzível.
Resultado modesto e honesto vale mais que tese forte sem sustentação.

### 1.1 Escopo simplificado (decisão de 26/07) — leia antes de tudo

O plano experimental elaborado (E1–E8, medições antes/depois por correção, aumento de
hardware) foi **cortado** em favor do mínimo que gera material para o artigo. **Isso
significa menos experimentos, não menos correção.** Continua valendo aplicar todas as
correções de baixo custo (T-00 a T-07) antes de medir qualquer coisa — "simples" descreve o
desenho experimental, não a qualidade do sistema medido. Um sistema que corrompe saldo sob
carga não gera número publicável nem em plano simples.

**Experimento central:** carga de estresse (RATE=1000 req/s) para ver quanto tempo cada
sistema aguenta antes de degradar. Não há medição dedicada de desvio contábil como
experimento — mas o gate de sanidade (`sum(balance)`) roda em **todo** run, porque sem ele
não dá para saber se o número reportado é confiável.

---

## 2. Regras de execução e registro

**O que a execução de um run produz:** correções de configuração e código pedidas
explicitamente; runs executados; evidências coletadas; números crus reportados **com o
caminho do arquivo que os contém**.

**O que não se faz, em nenhuma hipótese:**

1. **Inventar ou estimar números.** Se um dado não foi medido, escreve-se "não medido".
   Nunca preencher tabela com valor plausível.
2. **Misturar medição e redação.** A escrita do artigo é uma etapa separada, feita sobre as
   evidências já fechadas — não durante a coleta.
3. **Ampliar escopo.** Nada de Kubernetes, Flyway, observabilidade nova, refatoração
   arquitetural, troca de biblioteca, upgrade de versão. Isto é um TCC, não produção.
4. **Aplicar mudança em um sistema sem aplicar a equivalente no outro.** Assimetria não
   pedida destrói a comparação. Em dúvida, decidir antes de mexer.
5. **Ajustar o experimento para produzir o resultado desejado.** Anomalia se registra, não
   se maquia.
6. **Rodar `docker compose down -v` sem confirmar** que os dados do run anterior já foram
   coletados. O `-v` destrói o Postgres e o dado contábil é irrecuperável.

Ao fim de cada tarefa, registrar um resumo curto: o que mudou (arquivo + linha), o que
rodou, onde estão as evidências, e o que deu errado.

---

## 3. Estado verificado em 01/08/2026

**Nota de topologia:** a fumaça de 3.4 rodou **antes** da migração para dois computadores —
via `run-baseline.sh` (hoje obsoleto), máquina única, `localhost`. Ainda carregava o
confound do k6 competindo por CPU com os containers, mas o efeito é pequeno a RATE=50. Os
runs de estresse **devem** usar `cliente-carga.sh`, porque é ali que a disputa de CPU
deixaria de ser ruído e passaria a distorcer o resultado.

### 3.1 Correções T-00 a T-07 — todas aplicadas em 01/08/2026

| ID | Correção | Onde |
|----|----------|------|
| T-00 | `JAVA_OPTS` → `JAVA_TOOL_OPTIONS` | ambos os composes |
| T-02 | Gateway `cpus: 1.2` → `1.1` (paridade 4,0 CPU) | dist compose |
| T-03 | `minimum-idle: 0` em gateway e notification | dist yml |
| T-04 | Idempotência atômica no Redis — ver nota | dist |
| T-05 | `PESSIMISTIC_WRITE` (`findByIdForUpdate`), ordem por menor UUID | **ambos, idêntico** |
| T-06 | Heaps: mono 640m / gateway 420m / ledger 280m / notification 128m | ambos |
| T-07 | `synchronous_commit=on` no Postgres | **ambos, idêntico** |

**Nota sobre T-04:** a instrução original era trocar `put()` por `setIfAbsent()`
diretamente. `put()` também é reusado por `complete()`/`fail()` para *sobrescrever* o estado
depois que a chave já foi reivindicada — torná-lo condicional quebraria esses caminhos.
Solução aplicada: método novo `putIfAbsent()`, usado só na reivindicação inicial em
`IdempotencyManager.evaluate()`, retornando `inProgress()` quando outra requisição já
reivindicou a chave; `put()` permanece para as transições de estado subsequentes.

`JAVA_OPTS` estava morto porque o Dockerfile usa `ENTRYPOINT` em exec-form — resolvido via
`JAVA_TOOL_OPTIONS` no compose (a JVM lê essa variável sozinha), sem tocar o Dockerfile.

### 3.2 Primeiro baseline (RATE=800, pré-correções) — histórico, não usar

Ambos morreram de `OutOfMemoryError: Java heap space` (heap default = 25% do limite do
container). 95,6% / 99,4% de falha. Serviu para provar a necessidade de T-00/T-06 e para
resgatar o primeiro indício de lost update (mono +R$ 40,00 / 377 tx; dist −R$ 10,00 /
2.233 tx) — hoje irrelevante como número, pois T-05 já está aplicado.

### 3.3 Heaps aplicados

| Serviço | Limite do container | `-Xmx` |
|---------|--------------------|--------|
| mono `app` | 1 GB | 640m |
| dist `gateway` | 770 MB | 420m |
| dist `ledger` | 450 MB | 280m |
| dist `notification` | 310 MB | 128m |

Sempre `-Xms` = `-Xmx` e `-XX:+UseG1GC`. Após alterar, **run de fumaça obrigatório**
(60 s, RATE=50) antes de qualquer medição.

### 3.4 Fumaça pós-correções (01/08) — primeiro run válido do projeto

RATE=50, warmup 60 s + main 60 s, ambos os sistemas. **Zero restart, zero OOM,
`sum(balance) = 5.000.000.000,00` exato antes e depois, zero contas divergentes, zero chaves
duplicadas** nos dois. Mono: 4.501/4.501 (0% falha). Dist: 4.472/4.502 (0,67% falha, fila
drenada a zero, Redis sem eviction, 2,74 MB de 150 MB de memória).

**A declarar no artigo (não é bug, é diferença de definição de "sucesso"):** o p95 do
distribuído (~4,9 ms) é menor que o do mono (~9,8 ms) neste RATE — mas não é comparação
justa de "quem é mais rápido". O 202 do dist mede *aceite para processamento assíncrono*
(idempotência reivindicada + publish confirmado), não *liquidação*, que acontece depois no
ledger. A latência do mono mede o ciclo completo (lock, débito, crédito, commit). Comparar
os dois lado a lado sem essa ressalva reproduz o erro que a auditoria já apontou.

### 3.5 Estresse em máquina única (01/08) — registro do processo

RATE=1000 req/s, warmup 30 s a 250/s + 15 min a 1000/s, `run-stress.sh`, **k6 na mesma
máquina dos containers**.

| Métrica | Monolito | Distribuído |
|---|---|---|
| Requisições aceitas | 92.887 (29,8%) | 906.935 (100%) |
| `http_req_failed` | 70,2% | 0% |
| `dropped_iterations` | 595.781 | 566 |
| Throughput efetivo | ~103 req/s | 975 req/s |
| p95 | 30.001 ms (teto de timeout) | 140,9 ms |
| p50 | 16.680 ms | 6,2 ms |
| VUs máximos | 6.000 (teto do script) | 1.081 |
| Degradação sustentada | ~100 s | não ocorreu em 15 min |
| Restart / OOM | 0 / não | 0 / não |
| `sum(balance)` | exato | exato |

Falhas do monolito: 143.680 `request timeout` + 75.153 `connection reset by peer`.
**Nenhum erro de aplicação** — é saturação da fila de aceitação, não defeito lógico.

**Achado positivo:** mesmo em colapso total o monolito manteve integridade — zero restart,
zero OOM, invariante exata. Degradação de disponibilidade ≠ corrupção de dados.

**Bug corrigido, decisivo:** `analisar-degradacao.py` filtrava por `tags`/`phase::stress`,
formato inexistente no CSV do k6 v2.0 (a coluna correta é `scenario`, valores
`warmup`/`stress`), e comparava `metric_value` com a string `'1'` quando o valor real é
`'1.000000'`. Sem o conserto, o script reportaria "não degradou" para **os dois** sistemas,
escondendo o resultado principal atrás de um bug de parsing.

### 3.6 Duas ressalvas que bloqueiam o uso direto dos números de 3.5

**(a) O k6 local penaliza assimetricamente o monolito.** O k6 escalou até 6.000 VUs no run
do mono contra 1.081 no dist — seis mil goroutines competindo por CPU **com o próprio
sistema sob teste**. O cenário que já estava perdendo recebeu carga parasita que o vencedor
não recebeu. A diferença é real, mas inflada por magnitude desconhecida.

**(b) O "975 req/s" do distribuído é taxa de ACEITE, não de LIQUIDAÇÃO.** O run terminou
20:54:54; a checagem da fila foi 21:07:25, **12,5 min depois**. As 906.935 transações
estavam COMPLETED e a fila zerada, mas não se sabe *em que momento* entre 20:54 e 21:07 a
fila drenou. Se levou 10 min extras, a liquidação real foi ~580 tx/s, não 975. É a taxa de
liquidação que é comparável ao monolito, porque o monolito liquida dentro da requisição HTTP.

Ambas as ressalvas motivaram a migração para dois computadores (seção 4) e, depois, a
bateria final de seis runs que sustenta o artigo.

---

## 4. Protocolo de execução (obrigatório, sem exceção)

**Topologia: dois computadores separados** — um hospeda os containers (Docker), outro gera a
carga (k6). Elimina a disputa de CPU entre k6 e containers. Fluxo:

1. **No servidor:** `servidor-preparar.sh <sistema> <dir_repo>` — `down -v`, `up --build`,
   aguarda saúde local, imprime o IP para o cliente usar.
2. **Testar conectividade** a partir do cliente antes de qualquer carga:
   `curl http://<IP_SERVIDOR>:<PORTA_MGMT>/actuator/health`. Se falhar, é firewall ou IP
   errado — não é bug do sistema. (`cliente-carga.sh` já faz esse teste sozinho.)
3. **No cliente:** `cliente-carga.sh <sistema> <IP_SERVIDOR> stress|baseline [RATE]
   [DURATION] [rotulo]` — roda o k6 contra o servidor e salva `manifest.md`,
   `k6-stdout.txt`, `resultado-stress.json` localmente.
4. **De volta no servidor**, assim que o k6 terminar: `servidor-coletar.sh <sistema>
   <dir_repo> <mesmo_rotulo>` — gate de sanidade contábil, `docker inspect`
   (RestartCount/OOMKilled), logs, fila/Redis (dist).
5. **Juntar as duas pastas** (`<rotulo>-<sistema>-cliente` e `<rotulo>-<sistema>-servidor`,
   mesmo rótulo).

A carga vai **sempre** com `TARGET_BASE_URL` explícito — nunca confiar em default. Runs
históricos foram descartados por rótulo trocado entre 8081 e 8082.

No distribuído, aguardar **drenagem da fila e estabilização da contagem de `transactions`**
antes de considerar o run terminado — sem isso o distribuído é medido com trabalho pela
metade. Depois da drenagem confirmada, rodar `coletar-pos-drenagem.sh <dir_run> <sistema>`,
que grava o estado final do banco em `pos-drenagem.txt`. Sem esse arquivo, contagem final,
duplicidade e latência ponta a ponta ficam sem fonte.

**Um run só é válido se:** zero restart, zero `OutOfMemoryError` nos logs, falha real < 1%
(no run de estresse a falha é esperada — o objetivo é achar *quando* ela começa),
`dropped_iterations` = 0, e `sum(balance)` exatamente 5.000.000.000,00. Falhou qualquer
critério → run inválido, registrar o motivo, não usar.

**Cuidados específicos da topologia em dois computadores:**
- O IP do servidor pode mudar entre sessões (DHCP) — reconferir a cada dia de teste.
- A latência de rede entra na medição. Não é problema desde que seja **simétrica** entre
  mono e dist (mesma rede, mesmo caminho). Preferir cabo a Wi-Fi: rede sem fio com power
  save ligado chegou a dar RTT p90 de 68 ms contra 2,5 ms de tempo de serviço.
- O próprio cliente pode virar gargalo a 1000 req/s. Se `dropped_iterations` ou
  `http_req_blocked` altos aparecerem, suspeitar do cliente antes de concluir que o
  servidor não aguenta.

---

## 5. Como corrigir o lost update (T-05)

Aplicado **de forma idêntica nos dois projetos**. Ordem de travamento determinística é
obrigatória: sem ela, troca-se lost update por deadlock sob carga.

```java
// AccountJpaRepository (ambos os projetos)
@Lock(LockModeType.PESSIMISTIC_WRITE)
@Query("select a from AccountEntity a where a.id = :id")
Optional<AccountEntity> findByIdForUpdate(@Param("id") UUID id);
```

No serviço que move dinheiro (`ProcessPaymentService` no monolito, `SettlePaymentService`
no distribuído), dentro da transação:

```java
// trava SEMPRE na mesma ordem global para evitar deadlock
UUID first  = debitId.compareTo(creditId) < 0 ? debitId  : creditId;
UUID second = debitId.compareTo(creditId) < 0 ? creditId : debitId;
repo.findByIdForUpdate(first);
repo.findByIdForUpdate(second);
// só então ler saldos, validar fundos, debitar, creditar
```

Depois disso, `sum(balance) = 5.000.000.000,00` deixa de ser resultado e vira **gate de
validação** do run.

### 5.1 T-07 — `synchronous_commit=on` (não confundir com T-05)

`synchronous_commit` controla **durabilidade** (o commit espera o WAL ser gravado em disco
antes de retornar sucesso) — não tem nenhum efeito sobre lost update, que é problema de
**isolamento**. Ligar isso não substitui T-05 nem reduz o desvio contábil em um centavo. É
correção independente, justificada porque um sistema de pagamentos que confirma sucesso e
depois perde a transação numa queda é tão grave quanto os itens inegociáveis já listados.

Aplicado simetricamente nos dois `docker-compose.yml`. Pode mudar o ponto de saturação de
cada sistema, e a medição captura esse efeito como dado.

### 5.2 Por que NÃO inserir cache/fila no monolito (decisão fechada, não reabrir)

Fila (RabbitMQ) e cache de idempotência (Redis) no distribuído não são detalhe de
implementação incidental — são a definição da arquitetura assíncrona em estudo. Inseri-los
no monolito apagaria a própria variável independente da comparação (viraria
"distribuído-lite", não mais "monolito síncrono"). **Não fazer isso, mesmo que pareça
deixar os dois "mais parecidos".**

O que precisava de verificação era se o **mecanismo de idempotência** de cada lado dá
garantia equivalente — isso sim seria uma unfairness real. Verificado em código: o monolito
é atômico via `unique` constraint em `idempotency_key` + captura de
`DataIntegrityViolationException`. Depois de T-04, os dois têm garantia atômica
equivalente, cada um pelo mecanismo idiomático da sua arquitetura.

---

## 6. Condições que exigem decisão dos autores

Se qualquer destas condições aparecer, **parar e decidir explicitamente** antes de mexer:

- A mudança afeta só um dos dois sistemas e não é claramente compensada no outro.
- O run anterior não teve os dados coletados e seria preciso um `down -v`.
- Um resultado contradiz frontalmente o esperado (ex.: distribuído mais lento em tudo).
- Foi identificado um defeito não listado aqui. Registrar primeiro, corrigir depois.

---

## 7. Fatos já estabelecidos — não reinvestigar

- Virtual Threads **estão ligadas** (`spring.threads.virtual.enabled: true`) nos dois.
- Tracing desligado; Brave/Zipkin no classpath são peso morto sem custo de runtime.
- Logging simétrico (`root: WARN` nos dois). Não reintroduzir `INFO`.
- Postgres com configs diferentes entre cenários (`max_connections`, `shared_buffers`) —
  justificado pelos limites de memória distintos, **declarar na metodologia**.
- `hydra.redis.cache-enabled=false` desliga a idempotência inteira
  (`NoopIdempotencyCache`), não só um cache. Manter **sempre** `true`.
- O k6 gera `Idempotency-Key` únicas (`crypto.randomUUID()`) no perfil uniforme: o cache
  nunca dá hit. Os resultados de `result_cached.md` não têm explicação causal e **não vão
  para o artigo**. O perfil `realista` (ver `EXPERIMENTO-CARGA-REALISTA.md`) reenvia chaves
  de propósito e é o que exercita o caminho de idempotência.
- **`publisher-confirm-type: correlated` deve estar presente** no `application.yml` do
  distribuído. Sem ele, o gateway responde 202 sem confirmação do broker (perda silenciosa
  de mensagem). Se alguma edição o removeu, restaurar.
- **Resolvido:** o k6 rodava no mesmo host dos containers e competia por CPU — era limitação
  declarada. Passou a rodar em máquina separada (seção 4). Não reabrir a menos que a
  topologia mude.

> **Duas afirmações desta seção envelheceram e foram corrigidas depois de 01/08 —
> registradas aqui para que quem cite o texto original não se confunda:**
>
> - `synchronous_commit` **não** está mais `off`: T-07 o pôs em `on` nos dois composes
>   (conferível em `hydra-pay-*/docker-compose.yml`, linha do `command: postgres`).
> - `transactions.idempotency_key` **passou a ter** índice `UNIQUE` em 23/08, nos dois
>   sistemas (`schema.sql`). A consulta 3 do `check-contabil.sql` continua existindo, agora
>   como verificação redundante em vez de única rede.

---

## 8. Sequência de trabalho

1. Aplicar T-00 a T-07 (ver 3.1) — pré-requisito, não experimento.
2. Fumaça: 60 s, RATE=50, nos dois. Critério: zero OOM, zero restart, falha < 1%,
   `sum(balance)` exato.
3. Experimento de estresse: RATE=1000, teto 15 min, um run por sistema, pelo protocolo da
   seção 4.
4. `analisar-degradacao.py` sobre os CSVs gerados — momento de degradação sustentada.
   (Só aplicável a runs com `--out csv`; ver a ressalva sobre custo do CSV no `RUNBOOK.md`.)
5. Empacotar evidências (`manifest.md`, `k6-stdout.txt`, `resultado-stress.json`,
   `stats.csv`, `hostcpu.csv`, `pos-drenagem.txt`, `tabelas.txt`) e reportar.

Aumento do orçamento de hardware (4 CPUs / 2,5 GB) está **fora do escopo**.

### 8.1 Plano anterior (E1–E8, superado em 26/07 — registro)

O plano original prescrevia 8 experimentos numerados, com medição antes/depois de T-04 e
T-05 isoladamente, escada de carga em 4 níveis e um experimento condicional de escala de
hardware. Substituído pelo plano acima por decisão explícita dos autores, priorizando prazo
sobre completude. Não reativar sem confirmação.
