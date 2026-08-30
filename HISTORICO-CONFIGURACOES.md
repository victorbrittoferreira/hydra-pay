# Histórico de configurações do distribuído — memória viva

Toda alteração de limite de memória, com o resultado medido. Existe porque este projeto
reverteu decisões erradas três vezes por não ter esse registro à mão, e porque a diferença
entre a pior e a melhor configuração foi de **4,4×** sem uma linha de código mudar.

Orçamento fixo em **2500 MiB / 4,0 CPU**, idêntico ao monolito. Carga sempre 1000 rps,
15 min, perfil uniforme, gerador no notebook cliente por cabo.

---

## Tabela mestra

| # | data | gateway | ledger | notif | rabbit | postgres | redis | watermark | **transações** | alarme ON |
|---|---|---|---|---|---|---|---|---|---|---|
| 1 | 16/08 `00:54` | 805 | 632 | 405 | 333 | 250 | 75 | 235MB | 856.996 | 5,6% |
| 2 | 19/08 controle | 825 | 594 | 380 | 300 | 304 | 97 | 235MB | 712.850 | 32,3% |
| 3 | 19/08 rep1 | 805 | 632 | 405 | 333 | 250 | 75 | 235MB | **238.622** | 71,5% |
| 4 | 19/08 rep2 | 805 | 632 | 405 | 333 | 250 | 75 | 235MB | **208.216** | 76,1% |
| 5 | 19/08 rep3 | 805 | 632 | 405 | 333 | 250 | 75 | 235MB | 495.310 | 44,8% |
| 6 | 19/08 t60-r1 | 805 | 632 | 405 | 333 | 250 | 75 | 235MB | 154.667 | 79,2% |
| 7 | 19/08 t60-r2 | 805 | 632 | 405 | 333 | 250 | 75 | 235MB | 151.457 | 80,6% |
| 8 | 19/08 diag r1 | 805 | 602 | 385 | **383** | 250 | 75 | **370MB** | 822.047 | **0%** |
| 9 | 19/08 diag r2 | 805 | 602 | 385 | 383 | 250 | 75 | 370MB | 825.303 | **0%** |
| 10 | 19/08 rebal errado | 855 | 632 | 405 | 383 | **160** | 65 | 370MB | 728.676 | 0% |
| 11 | 19/08 rebal corrig. | 830 | 600 | 395 | 350 | 250 | 75 | 340MB | 894.748 | 0% |
| 12 | 19/08 **final** | **855** | 585 | 385 | 350 | 250 | 75 | 340MB | **906.891** | **0%** |
| 13 | 20/08 v2 | 855 | **609** | 385 | **316** | 250 | **85** | **300MB** | 906.579 | **0%** |
| 14 | 20/08 cpu-pg | 855 | 609 | 385 | 316 | 250 | 85 | 300MB | 906.952 | 0% |
| 15 | 20/08 cpu-led | 855 | 609 | 385 | 316 | 250 | 85 | 300MB | 906.142 | 0% |
| **16** | 20/08 **congelado** | 855 | 610 | 385 | 310 | 250 | 90 | 300MB | **906.734** | **0%** |
| 17 | 20/08 pg1.1+redis80 | 855 | 610 | 385 | 290 | 250 | 110 | **270MB** | 865.422 | 0% |
| 18 | 20/08 notif 0.20 | 855 | 610 | 385 | 290 | 250 | 110 | 270MB | **906.590** | **0%** |

Monolito, para referência: 874.017 / 902.388 / 907.118 (média **894.508**), com postgres
1400M + app 1100M.

---

## O que cada mudança ensinou

**#1 → #2 (`331fd5c`, "margem por volatilidade")** — deu 2σ ao postgres e tirou 33 MiB do
broker. Custou **−16,8%**. A volatilidade do postgres é pico de checkpoint, absorvido sem
prejuízo; a folga do broker é estrutural, separa flow control de OOM-kill. Ver A2.

**#2 → #3/4/5 (reversão aos limites de #1)** — **não** devolveu os 857 mil; entregou 208 a
495 mil com a configuração byte-idêntica à de #1. Provou que o problema não eram aqueles
limites, e expôs a dispersão que motivou toda a investigação. Ver A7.

**#6/7 (timeout do cliente 30 s → 60 s)** — pior resultado da série, e o alarme disparou em
**35 s exatos** nos dois. Timeout mais longo do cliente prejudica o servidor: quem desconecta
antes libera recursos que o gateway segurava. Ver A11, nota final.

**#8/9 (flow control efetivamente removido)** — saltou para 822-825 mil, com **zero** amostras
de alarme e o broker estabilizando em 308-318 MiB. Revelou o essencial: **a demanda real do
broker era ~318 MiB e o watermark estava em 224,1 — 94 MiB abaixo.** O flow control não
protegia de nada; disparava por limiar mal posto. Ver A11.

**#9 → #10 (postgres 250 → 160, critério `anon` × `file`)** — **erro**, custou −11,7% e
dobrou as recusas. Quase todo o `file` do postgres é `shmem` (o `shared_buffers`), não cache
descartável; cortar zerou o cache de página do SO e empurrou leitura para disco. Ver A14.

**#10 → #11 → #12 (rebalanceamento por demanda medida)** — 894.748 e depois **906.891**,
empatando e superando o monolito, com `backlog_full = 0` e `publish` = `deliver`. O gateway
precisava de 855: com 805 ficava **colado no teto** (805,0 e 804,8) e com 830 sobravam 2,7 MiB.

**#12 → #13 (34 MiB do broker para ledger e redis)** — vazão idêntica (906.579 contra
906.891) e **FALHA REAL caiu de 590 para 178**, com p95 de 62,0 para 59,5 ms. Neutro em
throughput, positivo em qualidade. O broker caiu ainda mais: pico interno de **217,8 MiB**
(contra 275,2) e 240,4 pelo cgroup em 316 — segue sendo o mais folgado, com 75,6 MiB.

Confirma um efeito de segunda ordem importante: **o pico do broker depende do regime, não só
da carga.** Ele picava em 331 MiB quando a fila acumulava; com o sistema equilibrado
(`publish` ≈ `deliver`, `backlog_full` = 0) caiu para 240. Dimensionar o broker pelo pico
medido em regime ruim leva a superdimensioná-lo.

**#14 (CPU: postgres 0,9 → 1,0; rabbitmq 0,9 → 0,8)** — o postgres é o único serviço que
satura CPU de forma sustentada: **75,1% de média e 95,9% de pico** contra um limite de 0,9.
É ele quem executa o duplo `SELECT ... FOR UPDATE` e o `insert` de cada transação. O rabbitmq
tem média de 48,1%, mas pica em 92,8% — o 0,1 sai de folga **média**, não de folga em pico, e
é trade-off real. Total mantido em 4,0.

Uso de CPU medido no run #12, para referência:

| serviço | limite | média | pico |
|---|---|---|---|
| postgres | 0,9 | **75,1%** | **95,9%** |
| ledger | 1,0 | 60,3% | 83,9% |
| gateway | 0,8 | 51,5% | 82,6% |
| rabbitmq | 0,9 | 48,1% | 92,8% |
| notification | 0,2 | **7,1%** | 9,8% |
| redis | 0,2 | 7,0% | 9,6% |

O notification consome 7,1% de CPU e 367 MiB para chamar um log desligado (ver A13).

---

## Regras que sobreviveram

1. **`limite = anon + shmem + margem`**, e o comportamento muda por tipo de processo: JVM é
   toda memória anônima e não reclamável (falta = OOM-kill); banco tem `shmem` intocável mais
   cache que evita I/O (falta = lentidão silenciosa); BEAM mede **abaixo** do que o cgroup vê.
2. **O watermark tem de acompanhar o tamanho do container** — e ficar entre o pico da
   contabilidade interna do broker e o limite do cgroup. Errar para baixo dispara flow control
   em operação normal; errar para cima deixa o kernel matar antes da proteção agir.
3. **Uma variável por run.** Empilhar mudanças produziu três diagnósticos errados em 16/08 e
   custou um run inteiro em 19/08.
4. **Reverter não é o mesmo que restaurar.** #3 tinha configuração byte-idêntica a #1 e
   resultado 3,6× pior. Sempre confirmar por medição.


---

## Configurações de CPU testadas em 20/08

A memória ficou congelada a partir de #13; o que variou foi CPU. Total sempre 4,0.

| # | postgres | ledger | gateway | rabbitmq | notif | redis | transações | FALHA REAL | p95 |
|---|---|---|---|---|---|---|---|---|---|
| 13 | 0,9 | 1,0 | 0,8 | 0,9 | 0,2 | 0,2 | 906.579 | 178 | **59,5 ms** |
| 14 | 1,0 | 1,0 | 0,8 | 0,8 | 0,2 | 0,2 | 906.952 | 550* | 66,0 ms |
| 15 | 1,0 | 1,1 | 0,8 | 0,7 | 0,2 | 0,2 | 906.142 | 1.075 | 86,5 ms |
| **16** | **1,0** | **1,1** | **0,8** | **0,8** | **0,15** | **0,15** | **906.734** | **0** | 103,8 ms |
| 17 | 1,1 | 1,0 | 0,8 | 0,8 | **0,10** | 0,20 | 865.422 | **29.062** | **2.273 ms** |
| **18** | 1,1 | **0,9** | 0,8 | 0,8 | **0,20** | 0,20 | **906.590** | **85** | **83,6 ms** |

\* dropped, não FALHA REAL

**A vazão travou em ~906 mil nas configurações #13 a #16** (0,09% de amplitude) — é platô, e o
teto provável é a taxa oferecida, não o sistema. O que discrimina as configurações é
**FALHA REAL e p95**, não vazão.

**#17 → #18 CONFIRMOU a causa.** O run #18 mudou **uma** variável (notification 0,10 → 0,20,
tirando do ledger) e recuperou tudo: p95 de 2.273 ms para **83,6 ms**, falhas de 29.062 para 85.
O culpado era o estrangulamento do notification — um serviço que **não faz nada** (ver A13) e
está **fora do caminho da resposta ao cliente**. Ver **A21**: o acoplamento de A6 dispara sem
o alarme do broker participar.

**#18 é a melhor cauda de toda a série** (p90 52,6 ms, p95 83,6 ms) e empata em vazão.
Candidata a substituir o #16 como configuração de referência.

**Trabalho estável (mediana da CPU, % da própria cota):**

| serviço | #16 | #17 |
|---|---|---|
| postgres | 74% | 85% |
| ledger | 60% | 73% |
| gateway | 66% | **83%** |
| rabbitmq | 57% | 72% |
| **notification** | **51%** | **78%** |
| redis | 44% | 43% |
| **CPU total consumida** | **2,53 núcleos** | **3,08 núcleos** |

**22% mais CPU queimada para 4,6% menos transações** — assinatura de trabalho desperdiçado
(espera, contenção), não de mais trabalho útil. O gateway subiu para 83% da cota **sem ter o
limite alterado**: ele reage à lentidão a jusante segurando requisições por mais tempo.

---

## 22/08 — dois runs INVÁLIDOS para comparação, mas com achado próprio

Máquina retomada de **hibernação** (mesmo boot de 19/08). Configuração do distribuído = #18,
monolito inalterado. Nada de software mudou.

| run | sistema | transações | mediana | p95 | dropped | estado da CPU |
|---|---|---|---|---|---|---|
| `2026-08-22a` | mono | **668.871** | 1.746,7 ms | 30.000 ms | 94.492 | ~2.529 MHz, **409 throttles** |
| `2026-08-22b` | dist | **835.779** | 7,4 ms | 29.997 ms | 24.813 | ~2.919 MHz, **8 throttles** |

Referência de 19–20/08: monolito 907.118, distribuído 906.590.

**NÃO COMPARAR ENTRE SI.** Entre um run e outro os autores alternaram o governor para
`powersave` e de volta para `performance`, o que restaurou o boost do processador. O monolito
rodou degradado e o distribuído não. A diferença de queda (−26,3% contra −7,8%) mede o
hardware, não as arquiteturas.

**O que estes runs valem:** demonstram que o estado do host domina o resultado, e que o ciclo
de governor recupera. Ver **A22**.

**Instrumentação adicionada em consequência:** `hostcpu.csv` nos dois monitores, com
frequência e uso separados por P-core e E-core, temperatura e contadores de throttling.

---

## 22/08 pós-reboot — a bateria de referência (4 runs, host verificado)

Máquina reiniciada (throttling zerado), quatro runs em sequência sem hibernar, `hostcpu.csv`
ativo pela primeira vez. Distribuído na configuração #18.

| # | sistema | perfil | transações | FALHA REAL | mediana | p95 | P-core médio |
|---|---|---|---|---|---|---|---|
| 19 | mono | uniforme | **906.390** | 272 | 8,1 ms | 158,1 ms | 3.464 MHz |
| 20 | dist | uniforme | 899.481 | 360 | 6,4 ms | 231,7 ms | 3.550 MHz |
| 21 | mono | realista | 906.564 | 179 | 9,8 ms | 215,8 ms | 3.380 MHz |
| 22 | dist | realista | **906.867** | 329 | **5,9 ms** | **101,2 ms** | 3.623 MHz |

Integridade perfeita nos quatro: `sum(balance)` exato, zero duplicata, zero restart, zero OOM.

**Amplitude de vazão: 0,8%.** Amplitude do P-core médio entre runs: 7%.

**É esta a bateria que o artigo deve citar** — todas as anteriores careciam de controle do
estado do host. Ver A23.
