# CONSOLIDACAO-TCC — massa bruta verificada do corpus Hydra Pay

> Produzido em 24/08/2026 conforme o roteiro de consolidação acordado. Nenhum run novo, nenhum
> código alterado, nenhum `down -v`. Todos os números abaixo foram **recomputados a partir
> dos artefatos brutos** salvo marcação em contrário.
>
> Marcas: **[A]** = recomputado/conferido no artefato bruto (caminho indicado) · **[C]** =
> só em documento consolidado, sem artefato · **[E]** = derivado por aritmética de valores [A].
>
> Corpus principal: **bateria v4** (6 runs, 23/08, perfil realista v2, 1000 rps × 15 min,
> modelo aberto, gerador em máquina separada por cabo). Orçamento idêntico: **4,0 CPU e
> 3.000 MiB por sistema** — mono: app 2,0/1500M + postgres 2,0/1500M; dist: gateway 0,8/890M,
> ledger 0,9/680M, notification 0,2/415M, rabbitmq 0,7/370M, postgres 1,2/450M, redis
> 0,2/195M ([A] `hydra-pay-*/docker-compose.yml` + `mem_limite` no `stats.csv` de cada run).
> Teto de admissão **desligado** (`HYDRA_ADMISSION_MAX=0`) nos seis.
> Parâmetros do gerador ([A] `runs/*-cliente/manifest.md`): `hot_accounts=3, hot_ratio=0.30,
> hot_debito_ratio=0.35, retry_max=3, rejeita_ratio=0.03, replay_ratio=0.05, replay_age=300,
> valor_modo=variado, timeout 30s, NO_CSV=1, DASHBOARD=0`.
> Ordem de execução (janelas [A] manifests): 23k 19:25–19:40 · 23l 19:42–19:58 ·
> 23m 20:21–20:37 · 23n 20:41–20:57 · 23o 21:02–21:18 · 23p 21:21–21:37 — mono e dist
> alternados, mesma sessão, sem hibernação no meio.

---

## 1. Levantamento consolidado (bateria v4)

### 1.1 Monolito — três repetições

Fontes: banco = `runs/2026-08-23{k,m,o}--v4-mono-r*-servidor/pos-drenagem.txt`;
cliente = `runs/2026-08-23{k,m,o}--v4-mono-r*-mono-cliente/{resultado-stress.json,k6-stdout.txt}`;
host = `hostcpu.csv`; containers = `stats.csv`; aplicação = `app.csv`; postgres = `db.csv`.

| métrica | r1 (`23k`) | r2 (`23m`) | r3 (`23o`) | dispersão |
|---|---|---|---|---|
| transações no banco (todas `COMPLETED`) [A] | **878.799** | **878.978** | **880.143** | amplitude **0,15%** |
| duplicatas [A] | 0 | 0 | 0 | — |
| invariante `sum(balance)` [A] | exata | exata | exata | — |
| req/s efetivo do k6 [A] | 1.006,97 | 975,16 | 1.007,56 | — |
| iterações / dropped [A] | 906.130 / 1.370 | 905.955 / 1.455 | 907.220 / 282 | — |
| `aceito` / `rejeitado` (4xx informado) / `replay` [A] | 878.615 / 27.331 / 184 | 878.730 / 27.066 / 159 | 880.143 / 27.077 / 0 | — |
| **FALHA REAL** [A] | **0** | **0** | **0** | — |
| retentativas [A] | 357 | 485 | 0 | — |
| latência k6 = ponta a ponta (síncrono): med / p90 / p95 [A] | 7,71 / 10,99 / 14,62 ms | 7,69 / 10,80 / 14,17 ms | 7,65 / 11,46 / 14,39 ms | p50 e p95 estáveis |
| latência k6: média / máx [A] | 43,35 / 30.000,75 ms | 51,06 / 30.000,90 ms | **14,18 / 6.779,40 ms** | média varia 3,6× |
| média mínima dos 5% mais lentos [E] (ver §4.3) | ≥ 589 ms | ≥ 751 ms | ≥ 11 ms | cauda só em r1/r2 |
| VUs ativos máx / alocados [A] `k6-stdout.txt` | 1.487 / 2.078 | 1.575 / 2.163 | **450** / 1.481 | — |
| CPU app (docker, % de 1 núcleo; cota 2,0) [A] | méd 113,5 / máx 207,1% | 107,9 / 205,1% | 112,3 / 202,3% | — |
| CPU postgres (cota 2,0) [A] | 95,7 / 192,9% | 90,3 / 204,8% | 94,0 / 165,7% | — |
| RAM máx app / postgres (limites 1500/1500 MiB) [A] | 999,0 / 742,8 | 1.013,0 / 739,5 | 988,4 / 735,7 | — |
| **CPU do host na janela de carga** [A] `hostcpu.csv` | usoP 20,4 / usoE 26,6% | 19,8 / 26,5% | 20,6 / 26,3% | ~constante |
| soma dos containers (cores) / host (cores) [E] | 2,10 / 2,94 | 2,05 / 2,91 | 2,09 / 2,93 | — |
| Δ`throttle_pkg` na janela [A] | **40** | **39** | **12** | — |
| freq. P-core média na janela [A] | 3.897 MHz | 3.947 MHz | 3.998 MHz | — |
| `esperando_lock` máx / deadlocks [A] `db.csv` | 75 / 0 | 71 / 0 | 33 / 0 | contenção real do hot wallet |
| `pool_esperando` méd/máx (Hikari) [A] `app.csv` | 20,9 / 1.188 | 6,2 / 342 | 0,8 / 79 | acompanha a cauda |

### 1.2 Distribuído — três repetições

Fontes: `runs/2026-08-23{l,n,p}--v4-dist-r*-servidor/` e `…-dist-cliente/`, mesmos arquivos,
mais `broker.csv`, `fila.csv`, e (só `23p`) `latencia-percentis-completos.txt`.

| métrica | r1 (`23l`) | r2 (`23n`) | r3 (`23p`) | dispersão |
|---|---|---|---|---|
| linhas em `transactions` [A] | **761.729** | **774.432** | **789.287** | amplitude **3,6%** |
| — das quais `COMPLETED` (liquidadas) [A] | **738.992** | **751.505** | **765.712** | amplitude 3,6% |
| — `INSUFFICIENT_FUNDS` (recusa NÃO informada) [A] | 22.737 | 22.927 | 23.575 | — |
| — `PENDING` órfãs [A] | 0 | 0 | 0 | (A31 não exercitado — ver §5) |
| duplicatas [A] | 0 | 0 | 0 | — |
| invariante [A] | exata | exata | exata | — |
| req/s efetivo do k6 [A] | 998,05 | 1.004,68 | 1.027,33 | — |
| iterações / dropped [A] | 798.660 / **103.826** | 810.260 / **92.551** | 826.280 / **76.410** | — |
| `aceito` (202) / `replay` / `in_progress` [A] | 750.870 / 5.251 / 1.500 | 763.383 / 5.383 / 2.349 | 778.343 / 5.351 / 1.880 | — |
| `rejeitado` informado ao cliente [A] | **0** | **0** | **0** | — |
| **FALHA REAL** (sem resposta até 30 s) [A] | **41.038** | **39.145** | **40.706** | — |
| — das quais liquidaram mesmo assim [E] = banco − 202s | **10.859** | **11.049** | **10.944** | ver §5.2 |
| retentativas [A] | 142.978 | 137.225 | 142.038 | — |
| latência k6 do 202 (não é ponta a ponta): med / máx [A] | 118,07 / 30.018 ms | 87,68 / 30.018 ms | 87,99 / 30.018 ms | — |
| **ponta a ponta pelo banco** (`COMPLETED`): média / p50 / p95 / máx [A] `pos-drenagem.txt` §6 | 1.058,4 / **139,2** / **3.751,1** / 12.803,1 ms | 1.515,6 / **190,5** / **6.417,8** / 12.518,5 ms | 3.527,4 / **543,7** / **23.401,7** / 35.251,7 ms | p50 varia 3,9× |
| p90 / p99 / p99,9 (só r3) [A] `latencia-percentis-completos.txt` | não recuperável | não recuperável | 9.140,1 / **30.518,8** / 31.678,1 ms | — |
| VUs ativos máx (alocados 8.346/8.129/8.228) [A] | ~8,3 mil | ~8,1 mil | ~8,2 mil | — |
| CPU gateway (cota 0,8) [A] | méd 73,0 / máx 88,0% | 70,0 / 87,2% | 72,3 / 86,3% | ~91% da cota |
| CPU ledger (cota 0,9) [A] | 61,7 / 95,8% | 60,6 / 95,9% | 65,9 / 94,5% | — |
| CPU postgres (cota 1,2) [A] | 88,2 / **127,3%** | 83,3 / 127,2% | 94,9 / 126,7% | máx = teto da cota |
| CPU rabbitmq (0,7) / notification (0,2) / redis (0,2) [A] | 46,0 / 7,9 / 6,2% | 46,0 / 7,7 / 6,0% | 48,7 / 8,1 / 6,3% | — |
| RAM máx: gw/led/not/mq/pg/rd (limites 890/680/415/370/450/195) [A] | 870/564/366/250/299/180 | 863/576/370/283/299/171 | 869/576/369/**336**/296/173 | gateway a 20 MiB do teto |
| **CPU do host na janela** [A] | usoP 38,2 / usoE 43,1% | 38,5 / 41,7% | 40,0 / 44,7% | — |
| soma dos containers (cores) / host (cores) [E] | 2,87 / **4,97** | 2,83 / **4,88** | 3,05 / **5,17** | ver §4.1 |
| Δ`throttle_pkg` na janela [A] | **5.769** | **5.809** | **4.971** | — |
| freq. P-core média na janela [A] | 3.652 MHz | 3.586 MHz | 3.603 MHz | ~350 MHz abaixo do mono |
| alarme do broker [A] `broker.csv` | 0 de 207 amostras | 0 de 239 | **2 de 216** (21:36:16, fim da carga; `bloqueadas` máx 5) | — |
| fila `ready` máx / publish ≈ deliver (carga) [A] `fila.csv` | 502 / 808≈805 /s | 3.251 / 821≈821 /s | **15.209** / 836≈830 /s | — |
| redis: `evicted_keys` / `expired` / `maxmemory` [A] `pos-drenagem.txt` §9 | **0** / 564.297 / 175M | 0 / 612.158 / 175M | 0 / 612.383 / 175M | despejo eliminado |
| `esperando_lock` máx / deadlocks [A] | 14 / 0 | 15 / 0 | 13 / 0 | — |
| `pool_esperando` gateway méd/máx [A] `app.csv` | **341,5 / 1.431** | 258,4 / 1.405 | 171,0 / 1.366 | pool de 30 saturado |
| `http_ativas` gateway méd/máx [A] | 484 / **1.500** | 391 / 1.500 | 399 / 1.500 | teto de 1.500 nos três |
| gates (restart/OOM/partida dobrada/dinheiro em recusada) [A] | 0/false/0/0 | idem | idem | — |

### 1.3 Leituras diretas do levantamento

- **Onde o distribuído da v4 gargala:** não é o broker (alarme 0–0,9%, fila quase sempre
  curta, publish≈deliver) nem lock de banco (máx 15). É o **gateway**: pool Hikari com até
  1.431 threads esperando conexão e concorrência HTTP cravada no teto de 1.500 nos três
  runs. Com a admissão desligada, o excedente vira espera de 30 s → FALHA REAL ~40 mil/run.
  O gateway da v4 faz trabalho de banco por requisição (gravar `PENDING` + fallback de
  idempotência — mudanças A28/A24), com 0,8 CPU e pool de 30.
- **O hot wallet reforçado finalmente produziu contenção** — e ela é maior no monolito
  (`esperando_lock` máx 75/71/33 contra 13–15 do dist, que serializa menos chegadas
  simultâneas no banco por estar represado no gateway). Zero deadlock nos seis runs.
- **A correção do redis eliminou o despejo:** `evicted_keys = 0` nos três runs
  (`maxmemory` 175M), contra 650–785 mil nos runs de 19–22/08.

---

## 2. Comparação entre os sistemas — o que é e o que não é comparável

### 2.1 Comparável diretamente (mesma semântica nos dois lados)

| dimensão | monolito (média de 3) | distribuído (média de 3) | razão |
|---|---|---|---|
| **pagamentos liquidados em 15 min** (`COMPLETED`) [A] | **879.307** | **752.070** | dist **−14,5%** |
| dispersão da vazão entre repetições [A] | 0,15% | 3,6% | 24× |
| requisições sem resposta até o timeout [A] | **0** | **40.296** | — |
| clientes informados de recusa por saldo [A] | 27.158 (média) | **0** (23.080 recusas gravadas só no banco) | — |
| duplicatas / invariante / partida dobrada [A] | 0 / exata / íntegra | 0 / exata / íntegra | empate |
| CPU do host na janela (cores, média) [E] | 2,93 | 5,01 | **1,71×** |
| — dentro dos cgroups [E] | 2,08 | 2,92 | **1,40×** |
| — fora dos cgroups (kernel de rede/runtime) [E] | 0,85 | **2,09** | **2,47×** |
| CPU do host **por pagamento liquidado** [E] | 2,93 c ÷ 977/s | 5,01 c ÷ 836/s | **2,0×** |
| Δthrottle na janela (média) [A] | 30,3 | 5.516,3 | **182×** |

### 2.2 Comparável com ressalvas declaradas (A33)

**Latência ponta a ponta** — mono pelo k6 (síncrono: a resposta só sai liquidada), dist pelo
banco (`updated_at − created_at`, só `COMPLETED`):

| percentil | mono (3 runs) | dist (3 runs) | razão |
|---|---|---|---|
| p50 | 7,65–7,71 ms | 139,2–543,7 ms | **18× a 71×** |
| p95 | 14,17–14,62 ms | 3.751,1–23.401,7 ms | **257× a 1.651×** |
| p99 | não coletado | 30.518,8 ms (só r3) | — |

Ressalvas, com direção: (i) instrumentos diferentes (relógio do cliente × relógio do banco) —
**neutra**; (ii) a medida do mono inclui a rede entre as máquinas — **favorece o dist**;
(iii) a do dist cobre só quem liquidou, excluindo as ~40 mil/run sem resposta — **favorece o
dist**; (iv) a amostra do mono inclui ~6% de respostas rápidas sem liquidação (27 mil
rejeições 4xx + 29 mil replays servidos da idempotência) — **favorece o mono**, magnitude
pequena (não muda ordem de grandeza; os p50/p95 do mono sobre os 94% restantes continuam na
casa de 7–15 ms). A ressalva (iv) não está declarada em A33 — ver §4.2.

### 2.3 NÃO comparável — não usar

- **`http_req_duration` bruta mono × dist** (200-após-liquidar × 202-ao-aceitar; A28). Vale
  também para toda a série histórica pré-v4.
- **Contagem de linhas em `transactions`** sem ajuste: o mono não grava recusas; o dist grava
  `INSUFFICIENT_FUNDS`. Comparar 879.307 com 775.149 (total de linhas) mistura semânticas —
  o par certo é `COMPLETED` × `COMPLETED`.
- **Recusas por saldo** (27 mil × 23 mil): no mono é resposta 4xx validada na hora; no dist é
  desfecho interno posterior a um 202. Semânticas diferentes; reportar separado, nunca como
  "o mono rejeita mais".
- **`dropped_iterations`** como métrica de sistema: depende do esgotamento de VUs do gerador
  (8 mil alocados no dist × ~2 mil no mono). É sintoma, não medida.

---

## 3. Verificação dos 35 achados

Legenda: **sustentado** (artefato confirma o número) · **parcial** (direção sim,
número exato não) · **não verificável** · **contradito**. Verificação própria +
a auditoria de 23/08 (`AUDITORIA-RUNS.md`).

| achado | veredito | base |
|---|---|---|
| A1 acoplamento watermark↔container | **sustentado** | [A] `broker.csv` controle/realista: picos 274,5/282,7 MiB e 14/44 transições — exatos |
| A2 realocação por volatilidade piorou | **sustentado** | [A] 856.996→712.850; p95 582,6→11.361,6 ms nos JSONs |
| A3 T-05 sob contenção (fraca) | **sustentado** | [M] manifest do run realista 19/08; a ressalva de contenção fraca está no próprio achado |
| A4 invariante sobreviveu a desligamento | **sustentado como incidental** | peso baixo declarado no próprio achado; sem artefato de crash |
| A5 painel web apaga o sumário | **sustentado** | [A] ausência do `resultado-stress.json` do run realista confirmada; reprodução é medição de sessão |
| A6 consumir exige publicar | **sustentado** | [A] assinatura completa no manifest §4 + `broker/fila/stats/db.csv` de `19b`; código conferido |
| A7 fator 4 com config idêntica | **sustentado** | [A] 208.216/238.622/495.310/856.996 + ordenação por alarme conferida |
| A8 equilíbrio sem folga (901≈901/s) | **sustentado** | [A/M] `fila.csv` de `00:54` |
| A9 alocador do Erlang enche o broker | **parcial** | tabela `memory_breakdown` é medição de sessão sem arquivo [C]; tempos-até-alarme e consequências conferem [A] |
| A10 mono previsível × dist não | **superado** (pelo próprio corpus, A16) | usar só como registro de trajetória; a dispersão era artefato de watermark |
| A11 limitado pelo flow control, não por capacidade | **sustentado** | [A] 822.047/825.303, FALHA 39/494, alarme 0, broker 318,4/308,8 MiB |
| A12 anon×file por container | **parcial** | medição de sessão [C]; corroboração [A]: gateway colado no teto (805,0/804,8) no `stats.csv` |
| A13 notification é stub; outbox é luxo aqui | **sustentado** | código lido; consumo do stub conferível em `stats.csv` (7–8% CPU, ~370 MiB) |
| A14 regra `anon+shmem+margem` | **sustentado** | [A] −11,7% (728.676) e `backlog_full` 2,2×; decomposição do postgres é [C] |
| A15 idempotência degrada em silêncio | **parcial** | evicted 784.805 [A] (`19l/redis.txt`); `expired 121.704` e `peak 50,03MB` **não localizáveis** |
| A16 fragilidade é o achado; 4,4× | **sustentado** | [A] trajetória completa 208.216→906.891 conferida |
| A17 trabalho de banco por transação | **não verificável** (registro de sessão) | `pg_stat` ao vivo [C]; o achado já se declara "a investigar" |
| A18 idempotência exposta (redis-só) | **sustentado** | [A] `idempotency_keys`=0 × 907.118; evicted; UNIQUE ausente à época |
| A19 mapa lock/idempotência | **sustentado** | leitura de código, verificada em 23/08 |
| A20 picos do postgres = autovacuum | **parcial** | distribuição de CPU recomputável [A]; contagens de autovacuum são de sessão [C] |
| A21 notification 0,05 CPU → p95 22× | **sustentado** | [A] p95 103,8/2.273,4/83,6 ms e falhas 0/29.062/85 nos JSONs #16/#17/#18 |
| A22 hibernação domina o resultado | **sustentado** (número do mono com ressalva) | [A] hostcpu/tabelas; 668.871 é [C], coletor mostra 666.857 |
| A23 bateria de referência 22/08 | **sustentado** | [A] 12 números de latência + vazões; 899.481 e 906.564 são [C]/[E] (aritmética aceito+falha) |
| A24 21.547 duplicatas / R$ 4,9 mi | **parcial** | direção fortíssima (mecanismo A15/A18/A19 + `evicted` 652.019 [A] + `idempotency_keys`=0 [A]); os números da consulta **não têm artefato** (banco destruído; par cliente de `22g/22h` ausente) |
| A25 custo do fallback −17%; gargalo é admissão | **parcial/contradito na magnitude** | componentes [A] conferem (789.249, backlog 78.989, falha 16.636, pool 0); mas `23c` sofreu throttling (Δ5.271) e `23d` não (Δ53) → **magnitude do −17% não está isolada**; e há −9% sem causa. O próprio inventário já rebaixou este achado |
| A26 hibernação ≠ throttling; ausência de boost | **sustentado** | [A] 426.018; 2.678 MHz com Δthrottle=0; `app.csv` 139/914/1.058 conferidos |
| A27 é distribuído de processamento, não de dados | **sustentado** | leitura de código |
| A28 mediam coisas diferentes; correção | **sustentado** | mudança verificada; 519,8 ms é N=1 [C]; consequência (gravar PENDING) visível nos dados da v4 |
| A29 controle de admissão validado | **sustentado como validação funcional** | [C] N=1; **desligado na v4** — nunca medido sob carga |
| A30 assimetria de garantia (bateria v2) | **parcial** | lado cliente todo [A] (`23g/23h`: aceito 878.049/532.771, rejeitado 27.183/0, 503=373.386, FALHA 0/0; alarme 85 amostras [A]); lado banco todo [C] (destruído): 546.569 coincide com `n_live_tup` do `tabelas.txt` [A-fraco]; 16.080 FAILED, 9.077 PENDING, 15,4 s/107 s sem artefato |
| A31 PENDING órfãs no `BACKLOG_FULL` | **parcial** | 9.077 sem artefato (banco destruído); mecanismo coerente com o código; **não exercitado na v4** (zero `backlog_full` nos três runs) — segue não testado pós-correção |
| A32 2× CPU e 184× throttling | **sustentado com correções** | ver §4.1 |
| A33 latência ponta a ponta 7,7 ms × 139–544 ms | **sustentado com correções** | ver §4.2 |
| A34 cauda do monolito | **parcial** | aritmética válida e correta; dois detalhes factuais errados — ver §4.3 |
| A35 mapeamento de teses | **sustentado com as ressalvas herdadas** | ver §4.4 |

---

## 4. Auditoria crítica de A32–A35

### 4.1 A32 — "o dobro de CPU e 184× de throttling"

**O que reproduzi exatamente [A]:** os Δ`throttle_pkg` (40/39/12 × 5.769/5.809/4.971 — batem
ao evento); usoP/usoE do mono (20,4/20,4/20,6 e 26,6/27,3/26,4 — exatos com filtro
`usoP+usoE>25`); usoP/usoE do dist com diferença ≤0,8 p.p. (o filtro declarado, "uso
combinado > 25%", é ambíguo — soma ou média — mas **todas** as variantes testadas, inclusive
sem filtro nenhum, dão a mesma figura: 1,9–2,0× no P-core). A janela não favorece nenhum
lado; a ordem alternada mono/dist elimina viés de ordem; as temperaturas em carga são
equivalentes (74–76 °C nos seis).

**Correções:**
1. **"184×" é arredondamento**: com as médias da própria tabela, 5.516,3÷30,3 = **182×**.
   Sem efeito prático; citar "~180×".
2. **As frequências citadas misturam janelas e uma não existe**: "3.404 e 3.293 MHz contra
   3.862 e 3.329" — 3.404 e 3.862 são médias do **arquivo inteiro** de `23l` e `23k` [A];
   3.329 é o arquivo inteiro de `23m` (**um run do monolito**, citado como se fosse
   contraste); 3.293 não foi localizado em nenhum recorte. Os valores corretos **na janela
   de carga** são: mono 3.897/3.947/3.998 MHz × dist 3.652/3.586/3.603 MHz [A] — a direção
   se mantém (dist ~350 MHz abaixo), com números defensáveis.
3. **A atribuição do dobro "a seis processos + AMQP + BEAM" precisa de decomposição** — e
   ela refina a leitura. Na janela de carga [E, §2.1]: dentro dos cgroups o dist usa
   **1,40×** a CPU do mono (2,92 × 2,08 cores); **fora dos cgroups** o dist gera **2,47×**
   (2,09 × 0,85 cores) — 42% da CPU de host do dist não está nos containers. Esse "fora"
   **não é instrumentação**: os coletores foram desenhados para evitá-la — `monitor-dist.sh`
   coleta fila e broker pela API HTTP de gestão justamente porque "`rabbitmqctl` sobe uma VM
   Erlang por chamada e contamina a medição" (comentário em `monitor-dist.sh:35-36`), e
   `redis-cli`/`psql` rodam via `docker exec`, com o custo contabilizado **dentro** dos
   cgroups. O que o dist deixa no host, específico dele, são dois `curl` + dois parsers
   `python3` a cada 5 s — desprezível diante de ~1,2 núcleos de diferença. O grosso do
   "fora" é, portanto, **kernel de rede** (veth/bridge/softirq dos saltos
   gateway↔broker↔ledger↔notification↔redis, que o cgroup do container não contabiliza) e
   runtime Docker — custo **atribuível à arquitetura**, só que invisível às cotas. A divisão
   fina kernel × runtime não é separável com os dados atuais. O headline "≈2× no host" está
   certo [A]; a frase "é trabalho executado (serialização, broker...)" fica **fortalecida**
   pela decomposição, com a emenda de que mais de um terço desse trabalho acontece fora dos
   containers, no kernel, e não aparece em nenhum `docker stats`.
4. A leitura 2 (throttling degrada o clock que o próprio dist usa) confere [A] e continua
   sendo confundidor declarado — e o throttling é **consequência** do consumo maior, não um
   fenômeno independente; apresentar como um pacote só.

### 4.2 A33 — "7,7 ms contra 139–544 ms"

**Números: todos reproduzidos [A]** (12 de 12 — k6 dos três monos; `pos-drenagem.txt` §6 dos
três dists; p99 de `23p`). A equivalência "síncrono ⇒ `http_req_duration` = ponta a ponta"
**se sustenta** semanticamente (o 201 do mono só sai após o commit).

**Correções:**
1. **"Três ressalvas, todas favoráveis ao distribuído" — não exatamente.** A ressalva 1
   (fontes diferentes) é **neutra**, não direcional: ambos os relógios medem duração no
   próprio referencial, sem skew envolvido. As ressalvas 2 e 3 são de fato pró-dist.
2. **Existe uma quarta ressalva, e ela é pró-mono**: a distribuição do mono inclui ~6% de
   respostas rápidas que não liquidam nada (27 mil rejeições 4xx + 29 mil replays servidos
   da idempotência), o que puxa os percentis do mono levemente para baixo. Magnitude
   pequena — não muda ordem de grandeza — mas a frase "todas favorecem o distribuído" é
   falsa como está.
3. **"O número honesto é 70× na mediana e 1.600× no p95" usa só o pior run do dist** (`23p`).
   O intervalo honesto sobre as três repetições é **18×–71× (p50)** e **257×–1.651× (p95)**.
   A conclusão qualitativa (duas a três ordens de grandeza) sobrevive em qualquer run.
4. Nota não dita em A33: a E2E do dist inclui liquidações ocorridas durante a drenagem
   pós-carga — comportamento real do sistema, mas vale declarar que a distribuição cobre
   aceitações do período de carga liquidadas até o esvaziamento da fila.

### 4.3 A34 — a cauda do monolito

**A derivação é válida e a aritmética confere [A]:** para cada run,
`(média − 0,95·p95)/0,05` é piso legítimo da média dos 5% piores (os 95% de baixo contribuem
no máximo `0,95·p95`): 589,2 / 751,4 / 11,0 ms — batem. A conclusão central (r1/r2 com cauda
pesada, r3 sem; o p95 idêntico esconde isso) **se sustenta** e é corroborada por evidência
independente [A]: máx 30.000,75/30.000,90/6.779,40 ms; `pool_esperando` máx 1.188/342/79;
VUs ativos máx 1.487/1.575/450.

**Dois erros factuais [A]:**
1. "r1 e r2 registraram **485 retentativas cada**" — r2 sim (485); **r1 teve 357**
   (`23k…/resultado-stress.json`, métrica `retentativas`).
2. "os VUs travaram em **1.000**" (r3) — o máximo de VUs ativos do r3 foi **450** (alocados
   1.481; `k6-stdout.txt`). O número 1.000 não existe em nenhum artefato do r3. A direção
   fica até mais forte (concorrência 3× menor que r1/r2), mas a frase está errada.

Adição quantitativa [E]: os 357/485 estouros de 30 s explicam só ~40–55% do excesso de média
de r1/r2 sobre r3 — a cauda não é apenas os timeouts; há massa entre 15 ms e 30 s.

### 4.4 A35 — o mapeamento de teses

**Aritmética conferida [A/E]:** liquidadas 879.307 × 752.070 (médias exatas dos
`pos-drenagem.txt`); sem resposta ~40.296; CPU 20,5/40,2%; dispersões 0,15%/3,6%;
"em nenhuma métrica medida o distribuído ficou à frente" — **confere** sobre o conjunto
medido na v4 (vazão, E2E, falha, dropped, dispersão, CPU, throttling, RAM de folga).

**Ressalvas de auditoria:**
- A tese principal herda as correções de A32 (§4.1: 1,40× dentro dos cgroups; "quase o dobro"
  vale para o host) e de A33 (§4.2: intervalo, não só o pior run). Com essas emendas, o
  enunciado se sustenta nos dados.
- T1 (assincronia esconde e desloca a espera): sustentada [A]; o "~88 ms" de mediana do 202
  vale para r2/r3 — **r1 teve 118 ms** [A]. O p99 de 30 s só existe para r3.
- T2 (integridade é ortogonal à arquitetura — mecanismo, não estilo): sustentada [A] nos
  seis runs; a "prova pela negativa" (A24) é **parcial** (números sem artefato, §3).
- T3: herda §4.1 integralmente — recomendo enunciar como "≈2× no host, sendo 1,4× dentro
  das cotas e o restante em trabalho de kernel/runtime/instrumentação não separável".
- A lista "o que os dados NÃO permitem afirmar" está correta mas incompleta — ver §6.
- A ressalva de justiça sobre a tese original (ADR-003, números de outra topologia) está
  correta e deve ser mantida.

---

## 5. Contradições encontradas (cliente × banco × documentos)

1. **`23m`: banco +89 sobre o cliente — VERIFICADA E EXPLICADA [A].** Cliente: 878.730
   aceitas + 159 replays = 878.889; banco: 878.978 (+89). O `k6-stdout.txt` mostra **91
   iterações interrompidas** no corte de 16m00s (hard stop): as requisições em voo morreram
   sem desfecho no cliente, e ≤91 delas liquidaram no servidor — 89 de fato liquidaram.
   Nos outros dois monos a conciliação é **exata**: r1 878.615+184 = 878.799 = banco;
   r3 880.143+0 = 880.143 = banco.
2. **Distribuído: ~11 mil pagamentos por run liquidados sem o cliente saber [E].**
   banco − 202s = 10.859 / 11.049 / 10.944 (r1/r2/r3) — todos dentro das ~40 mil FALHA
   REAL: o cliente esgotou 30 s, mas a transação foi aceita e liquidou. As ~29 mil
   restantes nunca viraram transação. **O cliente não tem como distinguir os dois casos** —
   é a quantificação, na v4, da resposta indeterminada (A30/0-ZERO-H). No monolito o
   equivalente é 0 / 89 (hard stop do gerador, não do servidor) / 0.
3. **O plano de execução registrava "alarme 0%" para `23p`; o artefato mostra alarme ON em 2 de 216
   amostras** (21:36:16, último minuto de carga; `bloqueadas` máx 5; fila `ready` máx
   15.209) [A] `broker.csv`. Não muda conclusão (0,9% do run), mas o registro está errado —
   e é um lembrete de que o A6 segue latente: o broker chegou a bloquear na v4.
4. **A32: frequência "3.293 MHz" não localizada** em nenhum recorte de nenhum `hostcpu.csv`
   da v4; "3.862 vs 3.329" compara arquivo-inteiro de um mono com arquivo-inteiro de
   **outro mono** (§4.1, item 2).
5. **A34: "485 retentativas cada" (r1 = 357) e "VUs travaram em 1.000" (r3: máx ativo 450,
   alocados 1.481)** [A] (§4.3).
6. **Órfãos herdados da auditoria de 23/08, confirmados ainda órfãos:** 899.481 (`22d`),
   668.871 (`22a`), 902.433/902.436 (`22h`), 906.734 (`20d`), `expired_keys` 121.704 e
   `used_memory_peak` 50,03 MB (A15), "226.413 expiradas" (A24), e os números de consulta
   de A24/A30/A31 (bancos destruídos). Estão corretamente listados em
   `INVENTARIO-CORPUS.md` §5.
7. **Conciliação interna do dist conferida [A]:** total de linhas = COMPLETED +
   INSUFFICIENT_FUNDS exato nos três runs (761.729 = 738.992+22.737; 774.432 =
   751.505+22.927; 789.287 = 765.712+23.575); duplicatas 0; nenhuma divergência
   banco-interno encontrada.

---

## 6. O que o corpus NÃO permite afirmar

Confirma as seis lacunas de `INVENTARIO-CORPUS.md` §4 e acrescenta as marcadas com ➕:

1. **p99**: só existe para `23p` (dist r3). Para o monolito **não existe em run nenhum** —
   e o piso derivado de A34 é média da cauda, não percentil. Irrecuperável na v4.
2. **Latência E2E do mono pelo banco**: inexistente (sem `updated_at`), mas a medida pelo k6
   é semanticamente equivalente (A33) — não é lacuna de conclusão, só de instrumento.
3. **Duplicatas em runs pré-v4**: não auditáveis (sem `pos-drenagem.txt`, bancos destruídos).
4. **Recusas do mono no banco**: não gravadas; comparação de recusas é semânticamente manca
   (§2.3).
5. **Capacidade × penalidade térmica**: não separadas (A32); exigiria par com `no_turbo=1`.
6. **Mais de uma instância / falha de serviço no meio do run**: nunca testados. Nada sobre
   escalabilidade horizontal ou tolerância a falha pode ser afirmado com estes dados.
7. ➕ **Custo isolado do fallback de idempotência**: a única medição (−17%, A25) está
   contaminada por throttling assimétrico; magnitude em aberto.
8. ➕ **O distribuído "com backpressure"**: a v4 rodou com admissão **desligada** e
   `backlog_full` = 0 — o modo de falha medido é espera de 30 s. A v2 (`23h`) mediu o modo
   com 503 (373.386), mas com **uma** repetição e sem separar `ADMISSION` de `BACKLOG_FULL`.
   Nenhuma bateria mediu o dist com o teto de admissão calibrado ligado, repetido 3×.
9. ➕ **A31 pós-correção**: as `PENDING` órfãs não ocorrem na v4 porque `backlog_full` = 0 —
   o caminho que as gerava **não foi exercitado**; a correção segue não testada.
10. ➕ **Decomposição da CPU fora dos cgroups** (kernel de rede × runtime Docker): não
    separável com os dados atuais (§4.1) — e ~42% da CPU de host do dist está lá. A parcela
    de instrumentação é estruturalmente desprezível (coleta via API HTTP + `docker exec`,
    desenhada para isso — `monitor-dist.sh:35-36`).
11. ➕ **Proporção do FALHA REAL que liquidou** só é conhecida agregada (~11 mil de ~40 mil);
    por requisição, o cliente não consegue saber — e o corpus não tem endpoint de consulta
    para fechar o ciclo (A27).
12. ➕ **Generalização**: tudo vale para 1000 rps, 15 min, este hardware (CPU hibrida x86-64 de 12 threads (4 P-cores + 8 E-cores), boost
    sensível a hibernação), n=3, uma máquina servidor. Acima de 1000 rps não há dado nenhum
    (nenhum run com RATE>1000 no corpus inteiro).
13. ➕ **Efeito das mudanças de 23/08 16:53 (`e6e195b`) fora da v4**: a v4 é a única medição
    do orçamento de 3.000 MiB; os históricos (2.500 MiB) não são comparáveis a ela em nível
    absoluto — comparar v4 com baterias anteriores mistura orçamento, perfil e correções.

---

## 7. Nota final de método

A bateria v4 é internamente consistente e os gates passaram nos seis runs. Os dois fatores
que inclinam o experimento **a favor** do distribuído (afinação assimétrica ao longo de
quatro semanas; `notification` stub) estão registrados em `INVENTARIO-CORPUS.md` §7 e
**fortalecem** o resultado desfavorável a ele. Na direção oposta, registre-se também:
o gateway do dist na v4 carrega trabalho novo introduzido em 23/08 (gravar `PENDING` +
fallback de idempotência no banco) que o "app" do mono sempre teve embutido — é simetria de
garantia, mas mudou o perfil de custo do gateway na mesma sessão em que a bateria rodou; e o
teto de 1.500 requisições simultâneas observado no gateway [A] sugere um limite de servidor
HTTP herdado de configuração anterior, não documentado nos consolidados. Nenhum dos dois
inverte resultado; ambos pertencem à metodologia.
