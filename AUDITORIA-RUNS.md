# AUDITORIA-RUNS — inventário auditado do histórico de testes (até 23f, 23/08/2026)

> Produzido em 23/08/2026 conforme o roteiro de auditoria acordado. Trabalho de leitura e
> organização: **nenhum container foi subido, nenhuma carga rodada, nenhum arquivo de
> dados alterado**. Corte temporal: execuções em `runs/` até e incluindo
> `2026-08-23f--smoke-pos-gui`. Os diretórios `2026-08-23g--v2-mono-r1-servidor` e
> `2026-08-23h--v2-dist-r1-servidor` existem no disco mas estão **fora do corte** e não
> aparecem neste inventário.
>
> **Orçamento vigente nos dados:** todo número deste relatório foi medido com
> **2.500 MiB / 4,0 CPU por sistema** (monolito: postgres 2,0 CPU/1400M + app 2,0 CPU/1100M,
> `-Xmx690m` — `estado-congelado/mono-docker-compose.yml`; distribuído: configuração
> indicada por run, ver §1.4). O compose atual no git (3.000 MiB, commit `e6e195b` de
> 23/08 16:53) **não corresponde a nenhum dado deste inventário**.
>
> **Marcas de procedência usadas:**
> - **[A]** = conferido por mim no artefato bruto (caminho indicado).
> - **[C]** = presente só em documento consolidado (`ACHADOS-PARA-O-ARTIGO.md`,
>   `HISTORICO-CONFIGURACOES.md`, notas de trabalho não publicadas); artefato bruto não
>   localizado.
> - **[M]** / **[H]** para orçamento: declarado em manifesto / inferido pela data cruzando
>   com `HISTORICO-CONFIGURACOES.md` e `estado-congelado/`.

## 0. O corpus

140 diretórios em `runs/`: 61 do lado servidor, 47 do lado cliente (os seis `-cliente` de
23/08 foram copiados do computador cliente em 23/08, depois do fechamento do corte), e o
restante são runs antigos da era de gerador local (formato próprio), 10 diretórios
`*-servidor-monitor` de 02–03/08 (só CSVs de monitor, sem k6 pareado identificável) e 2
órfãos (`2026-08-04-pre-reset-orfao`, `2026-08-02-0153` sem JSON).

**Separação por utilidade:**

| grupo | execuções | serve para o artigo? |
|---|---|---|
| Bateria de referência 22/08 pós-reboot (`22c`–`22f`) | 4 | **sim** — única comparação mono×dist com host verificado |
| Replay de idempotência (`22g` dist, `22h` mono) | 2 | **sim** — evidência do A24 (com lacunas de artefato, ver §2.1) |
| Série do distribuído 19–20/08 (`19b`…`20f` + controle + `00:54` de 16/08) | ~15 | sim — dispersão, causa e correção (A6–A16, A21) |
| Monolito 19/08 (`19g`, `19h`, `19i`) | 3 | sim — dispersão do monolito |
| 23/08 madrugada (`23a`–`23d`) | 4 | só a `23d` sem ressalva de host; `23a`–`23c` empilham variáveis |
| 23/08 manhã (`23e`, `23f`) | 2 | `23e` só como evidência de A26; `23f` é fumaça de 5 min |
| 22/08 pós-hibernação (`22a`, `22b`) | 2 | só como evidência de A22; **inválidos para comparar arquiteturas** |
| 16–17/08 (cabo, primeiras tentativas) | ~10 | contexto; runs com falha alta e configuração em fluxo |
| Pré-16/08 (gerador no mesmo host ou WiFi) | ~50 | **não** — confound de rede/gerador declarado (limitação 7); nenhum número daqui deve ir ao artigo |

---

## 1. Dados disponíveis no histórico

### 1.1 Vazão efetiva contra a alvo (1000 req/s × 15 min = 900.000 nominais)

"Transações" = linhas em `transactions` no fim do run (trabalho liquidado). Orçamento:
2.500 MiB / 4,0 CPU em todos, salvo nota.

**Bateria de referência, 22/08 pós-reboot** — mono inalterado, dist na configuração #18
(orçamento [H] via `HISTORICO-CONFIGURACOES.md` + `estado-congelado/`; estes runs não têm
`manifest-servidor.md`):

| run | sistema | perfil | transações | procedência do valor |
|---|---|---|---|---|
| `22c--pos-reboot-mono-uniforme` | mono | uniforme | **906.390** | **[A]** `runs/2026-08-22c--pos-reboot-mono-uniforme-servidor/tabelas.txt` (último bloco, 20:52:11); bate com aceito+falha do k6 (906.118+272) |
| `22d--pos-reboot-dist-uniforme` | dist | uniforme | **899.481 [C]** | consolidados; último valor do coletor é **898.964 [A]** (`tabelas.txt`, 21:10:16 — coletor parou antes do fim da drenagem); aceito+falha do k6 = 899.486 |
| `22e--pos-reboot-mono-realista` | mono | realista | **906.564 [C]** | = aceito+falha do k6 (906.385+179) **[A]** `…22e…-mono-cliente/resultado-stress.json`; último valor do coletor é 898.384 (21:28:26, antes da cauda terminar) |
| `22f--pos-reboot-dist-realista` | dist | realista | **906.867** | **[A]** `tabelas.txt` (último bloco) = aceito+falha do k6 (906.538+329) |

Amplitude dos quatro: **0,8%** (898.964–906.867 pelos valores [A]). Empate técnico.

**Monolito, três repetições (19/08, uniforme):** [M]

| run | transações | fonte |
|---|---|---|
| `19g--mono-uniforme-r1` | **902.388 [M]**; último bloco do coletor 902.706 **[A]** (amostra posterior ao manifesto) | `runs/2026-08-19g--mono-uniforme-r1-servidor/manifest-servidor.md`, `tabelas.txt` |
| `19h--mono-uniforme-r2` | **907.118** [M]=[A] exato | idem `19h` |
| `19i--mono-uniforme-r3` | **874.017 [M]**; último bloco do coletor 873.469 (cauda após parada do coletor) | idem `19i` |

Média 894.508 (bate com `HISTORICO-CONFIGURACOES.md`). CV 2,0%, amplitude 3,8%.

**Distribuído, a trajetória 19–20/08 (uniforme, mesma carga, mesmo código):** [M] até
`19n`; `20a`–`20f` sem manifesto, transações conferidas em `tabelas.txt` **[A]**:

| run | configuração (memória gw/led/not/mq/pg/rd — watermark) | transações |
|---|---|---|
| `00:54` 16/08 (`2026-08-16--00-54-dist-1000`) | 805/632/405/333/250/75 — 235MB | **856.996 [M]** |
| `19--uniforme-dist-controle` | 825/594/380/300/304/97 — 235MB (`331fd5c`) | **712.850 [M]** (número pós-drenagem; coletor parou em 712.042) |
| `19b--uniforme-pos-revert` (rep1) | reversão byte-idêntica ao `00:54` | **238.622** [M]=[A] |
| `19c--uniforme-rep2` | idem | **208.216** [M]=[A] |
| `19d--uniforme-rep3` | idem | **495.310** [M]=[A] |
| `19e--timeout60-r1` / `19f--timeout60-r2` | idem, timeout do cliente 60 s | **154.667** / **151.457** [M]=[A] |
| `19j--DIAG-sem-flowcontrol` | watermark 370MB, mq 383 | **822.047** [M]=[A] |
| `19k--DIAG-sem-flowcontrol-r2` | idem | **825.303 [M]**; coletor 824.347 |
| `19l--rebalance-medido` (erro: pg 160) | 855/632/405/383/160/65 — 370MB | **728.676** [M]=[A] |
| `19m--rebalance-corrigido` | 830/600/395/350/250/75 — 340MB | **894.748 [M]**; coletor 894.723 |
| `19n--rebalance-final` (#12) | 855/585/385/350/250/75 — 340MB | **906.891** [M]=[A] |
| `20a--rebalance-v2` (#13) | 855/609/385/316/250/85 — 300MB | **906.579** [A] |
| `20b--cpu-postgres` (#14) | idem, CPU pg 1,0/mq 0,8 | **906.952** [A] |
| `20c--cpu-ledger` (#15) | CPU led 1,1/mq 0,7 | **906.142** [A] |
| `20d--cpu-mq-redis-ttl` (#16, congelado) | 855/610/385/310/250/90 — 300MB | **906.734 [C]**; coletor **906.370 [A]** (última amostra 02:00:37; ver §2.1) |
| `20e--pg11-redis80-ttl5` (#17, notif CPU 0,10) | 855/610/385/290/250/110 — 270MB | **865.422** [A] |
| `20f--notif02` (#18, notif CPU 0,20) | idem, notif 0,20 | **906.590** [A] |

Fator entre o pior e o melhor da mesma configuração byte-idêntica (`208.216` → `856.996`):
**4,1×**; entre a pior e a melhor configuração do dia 19/08: **4,4×** (208.216 → 906.891).
Platô de ~906 mil nas configurações #13–#16 e #18 (amplitude 0,09%).

**22/08 pós-hibernação (inválidos para comparar arquiteturas entre si — A22):**

| run | transações | fonte |
|---|---|---|
| `22a--pos-hibernacao-mono` | **668.871 [C]**; último bloco do coletor **666.857 [A]** (19:18:27, antes da cauda) | `tabelas.txt`; consolidados |
| `22b--pos-hibernacao-dist` | **835.779** [A]=[C] exato | `tabelas.txt` |

**Replay de idempotência, 22/08 (REPLAY_RATIO=0.05, REPLAY_AGE=300):**

| run | transações | fonte |
|---|---|---|
| `22g--replay300-dist` | **867.632** **[A]** `runs/2026-08-22g--replay300-dist-servidor/tabelas.txt` (último bloco, 22:32:59) | |
| `22h--replay300-mono` | **902.433 [C]**; último bloco do coletor **901.280 [A]** (22:50:02, antes da cauda) | |

**23/08 (todas dist, perfil realista com replay; sem manifesto servidor; orçamento [H] =
configuração do commit `ac41c4a` salvo o que cada rótulo indica):**

| run | transações | estado do host (Δ`throttle_pkg`; P-core médio na janela de carga, filtro `uso_p_pct>20`) **[A]** `hostcpu.csv` |
|---|---|---|
| `23a--fallback-unique` | **696.943 [A]** `tabelas.txt` (HANDOFF cita 696.943 idem) | Δ=4.079; 3.614 MHz — **e o postgres do monolito estava no ar por engano** (fonte: HANDOFF; consumindo até 991 MiB fora do orçamento) |
| `23b--redis-fix` | **648.762 [A]** | Δ=1.600; 3.135 MHz |
| `23c--ledger340-mq07` (com fallback) | **656.844 [A]** — no bloco de **02:46:06** do `tabelas.txt`; o **último bloco do arquivo (12:15:45) mostra 181.324 e está CONTAMINADO** pelo run `23f` (o coletor ficou vivo ~9,5 h) | Δ=5.271; 3.160 MHz |
| `23d--rollback867-semfallback` | **789.249 [A]** (estável nos 2 últimos blocos) | **Δ=53; 3.493 MHz — único run de 23/08 com host limpo** |
| `23e--pos-hibernacao2` | **426.018 [A]** | Δ=0; **2.678 MHz** — host degradado por hibernação (A26) |
| `23f--smoke-pos-gui` | **181.324 [A]** — **run de 5 min**, não de 15 | Δ=3.330; 3.674 MHz |

Recomputei os Δ e os P-core médios de todos os `hostcpu.csv` com o filtro declarado: batem
com a tabela de referência em todos os seis runs.

**Vazão pelo lado do gerador (req/s efetivo do k6, `resultado-stress.json` → `http_reqs.rate`)**
está disponível para todas as execuções com par `-cliente` (47) — ex.: `22f` = 975,48 req/s
contra 1000 alvo; `23d` = 957,89; `23e` = 662,20.

### 1.2 Latência (k6: mediana / p90 / p95 / máx, em ms)

⚠️ **Ressalva A28, vale para TODA esta subseção:** até 23/08 o k6 cronometra coisas
diferentes — o monolito devolve 200 **após liquidar**, o distribuído devolve 202 **ao
aceitar**. Nenhuma comparação de latência mono×dist abaixo é ponta a ponta. Comparações
mono×mono e dist×dist permanecem internamente válidas. Fonte de todos os valores:
`runs/<rotulo>-cliente/resultado-stress.json` **[A]**.

**Bateria de referência 22/08:**

| run | mediana | p90 | p95 | máx |
|---|---|---|---|---|
| `22c` mono uniforme | 8,0634 | 22,7895 | 158,0926 | 30.000,84 |
| `22d` dist uniforme | 6,4428 | 124,7018 | 231,7140 | 30.000,83 |
| `22e` mono realista | 9,7568 | 91,1066 | 215,8167 | 30.000,84 |
| `22f` dist realista | 5,9072 | 64,5413 | 101,2027 | 30.000,88 |

**Monolito 19/08:** `19g` 8,8841 / 30,4570 / 201,0085 / 30.001,58; `19h` 8,8976 / 25,6349 /
115,3868 / 30.000,85; `19i` 9,7262 / 164,3297 / 1.659,4159 / 30.016,34.

**Distribuído — extremos da dispersão (mesma configuração):** `00:54` 5,3565 / 74,7443 /
582,6450 / 30.005,06; rep1 5.830,0002 / 29.999,99 / 30.000,37 / 30.019,65; rep2 7.245,6651 /
30.000,07 / 30.000,40 / 30.019,32; rep3 34,4559 / 29.999,36 / 30.000,10 / 30.017,01.

**Distribuído bem dimensionado:** `19n` 5,2681 / 36,3902 / 61,9855 / 30.000,89;
`20d` (#16) 5,4322 / 60,4970 / 103,8478 / **3.079,88** (único run 15 min com máx < 30 s);
`20f` (#18) 5,4346 / 52,5870 / 83,5651 / 30.000,90. Piora isolada `20e` (#17, notif 0,10):
6,5390 / 153,5221 / **2.273,3999** / 30.005,23.

**22/08 pós-hibernação:** `22a` mono 1.746,6663 / 29.997,69 / 29.999,84; `22b` dist 7,3892 /
886,4191 / 29.997,39.

**23/08 (realista com replay — não comparável ao perfil uniforme):** `23a` 12,9157 /
29.997,67 / 29.999,86; `23b` 184,8862 / 29.997,60 / 29.999,96; `23c` 97,1985 / 29.997,60 /
29.999,95; `23d` 18,6125 / 3.943,58 / 20.794,88; `23e` 3.092,1331 / 29.999,74 / 30.000,14;
`23f` 15,2986 / 29.999,78 / 30.000,17.

**Latência ponta a ponta:** só existe **uma** medição (N=1, ver §1.7); a coluna
`updated_at` que a viabiliza só existe no distribuído (`BACKLOG.md`, seção ASSIMETRIA).

### 1.3 Taxa de erro e desfechos

Fonte: `resultado-stress.json` de cada run **[A]**. FALHA REAL = `outcome_falha` (sem
resposta até o timeout ou 5xx); `backlog_full` = 503 imediato do broker; `dropped` =
iterações que o k6 nem enviou.

| run | `http_req_failed` | FALHA REAL | `backlog_full` | dropped |
|---|---|---|---|---|
| `22c` mono uni | 0,0300% | 272 | — | 1.112 |
| `22d` dist uni | 0,8585% | 360 | 7.426 | 589 |
| `22e` mono real | 0,0395% | 179 | — | 937 |
| `22f` dist real | 0,0725% | 329 | 0 | 634 |
| `19h` mono r2 | 0,0143% | 130 | — | 383 |
| `19i` mono r3 | 3,6341% | 32.880 | — | 2.746 |
| rep1 `19b` | 49,18% | 162.584 | 58.030 | 458.935 |
| rep2 `19c` | 54,57% | 171.422 | 67.039 | 470.535 |
| `19j` diag | 9,32% | **39** | 84.427 | 1.027 |
| `19k` diag r2 | 8,95% | 494 | 80.553 | 1.644 |
| `19n` final | 0,0651% | 590 | 0 | 596 |
| `20d` (#16) | 0,0000% | **0** | 0 | 768 |
| `20e` (#17) | 3,2688% | 29.062 | 0 | 18.427 |
| `20f` (#18) | 0,0094% | 85 | 0 | 912 |
| `23c` com fallback | 26,19% | 73.303 | 62.341 | 117.395 |
| `23d` sem fallback | 14,79% | 16.636 | 78.989 | 45.220 |
| `23e` pós-hib. | 32,86% | 84.081 | 23.655 | 376.296 |

### 1.4 Consumo de CPU e memória

- **Uso de CPU por serviço (dist, run #12/`19n`, janela de carga)** — tabela em
  `HISTORICO-CONFIGURACOES.md`; conferi por recomputação em
  `runs/2026-08-19n-…-servidor/stats.csv` **[A]**: postgres **pico 95,9%** (bate exato;
  média 75,1% [C] contra 79,2% na minha janela — diferença de recorte de janela, não de
  dado), ledger 60,3%/83,9%, gateway 51,5%/82,6%, rabbitmq 48,1%/92,8%, notification
  7,1%/9,8%, redis 7,0%/9,6% [C].
- **Demanda de memória no pico (dist, 1000 rps uniforme)** — gateway **824,1 MiB** de
  855 conferido **[A]** em `19n/stats.csv` (amostra 23:49:04, 96,38%); demais valores
  (ledger 574,8; notification 367,2; rabbitmq 286,0; postgres 232,3; redis 74,7; soma
  2.359,1 de 2.500) em `ACHADOS` A16 [C], derivados dos `stats.csv` da mesma série.
- **Decomposição `anon`×`file`×`shmem`** (A12/A14): medição de sessão via cgroup v2;
  números (gateway 789M anon/0 file; postgres 24M anon/205M file, sendo ~121M shmem)
  **não têm arquivo bruto em `runs/`** [C].
- **Broker:** pico interno 318,4 MiB (`19j`) e 308,8 (`19k`) contra cgroup 331,4;
  decomposição `memory_breakdown` com `reserved_unallocated` = 119,7 MiB (47,35%) e
  `queue_procs` = 9,9 MiB (3,92%) — medição de sessão durante `19f` [C], sem arquivo bruto.
- **Host:** `hostcpu.csv` existe em 12 runs (22c→23f) **[A]**; freq. P/E-core, uso, temp.,
  contadores de throttle a cada 5 s. Todos os valores citados conferidos (§1.1).

### 1.5 Idempotência e duplicatas

- **O gate `sum(balance)` é exato em todos os runs com manifesto** ("desvio 0,00") e
  **é cego para duplicatas** (cada duplicata é transferência válida; A24).
- **`22g` (dist, replay):** duplicatas **21.547**, transações extras 43.094, valor
  **R$ 4.909.730,87**, chaves distintas 846.085, taxa de duplicação 89,4% dos reenvios —
  **todos [C]** (ACHADOS/HANDOFF/BACKLOG). A consulta SQL que os produziu **não está
  arquivada em `runs/`**. Corroboração indireta **[A]**: `tabelas.txt` de 22g
  (transactions 867.632; `idempotency_keys` = **0** linhas) e `redis.txt`
  (`evicted_keys` **652.019**, `keyspace_misses` **879.110** — batem com A24).
- **`22h` (mono, replay):** duplicatas **0**, reenvios 28.509, transações 902.433, linhas
  em `idempotency_keys` 902.436 — **[C]**. Corroboração **[A]** no último bloco do
  `tabelas.txt`: `idempotency_keys` = 901.280 = `transactions` = 901.280 (razão 1:1 até a
  última amostra do coletor, que parou antes da cauda).
- **`23d` (rollback sem fallback):** duplicatas **21.315 [C]**; **`23a`–`23c` e runs pós-fix:
  zero duplicatas [C]**.
- **Despejo do redis (mecanismo do defeito)** **[A]** nos `redis.txt`: `19l` evicted
  **784.805** (origem do número de A15 — o A15 não citava o run; é o `19l`); `19j` 779.501;
  `19n` 770.257; `22d` 682.854; `22f` **680.454** (bate com A23/A24); `22g` 652.019.
- **Aritmética de sobrevivência de chave (A24):** 906.867 criadas − 680.454 despejadas −
  3.615 expiradas (último valor arquivado em `22f/redis.txt` **[A]**) = **222.798 vivas** —
  consistente com os "~222 mil em regime" de A24. A forma "680.454 + 226.413 expiradas"
  do A24 não é reprodutível no arquivo arquivado (226.413 = expiradas **+ vivas**;
  provável leitura de INFO posterior, não arquivada).

### 1.6 Estado do host (variável dominante)

- Duas degradações por hibernação, medidas: **−26,3%** no monolito (907.118 → 668.871 [C];
  666.857 no coletor [A], 22/08) e **−35,1%** no distribuído (656.844 → 426.018, ambos [A],
  23/08 — cálculo sobre `23c`→`23e`, mesma configuração). Os dois percentuais **não são
  comparáveis entre si** (sistemas, dias e perfis diferentes).
- P-core médio na janela de carga: saudável 3.380–3.674 MHz; degradado **2.678 MHz** com
  **Δthrottle = 0** (não é throttling, é ausência de boost). **[A]** `hostcpu.csv` dos 12
  runs instrumentados.
- Throttling térmico por runs consecutivos (madrugada de 23/08): Δ = 4.079 / 1.600 / 5.271
  em `23a`/`23b`/`23c` **[A]**.

### 1.7 Medições pontuais fora do protocolo de run (N=1 cada — não misturar com carga)

| medição | valor | procedência |
|---|---|---|
| Latência ponta a ponta no dist (`updated_at − created_at`), 1 transação manual | **519,8 ms** | [C] A28; sem arquivo em `runs/` |
| Validação do controle de admissão (teto 2, 60 requisições simultâneas) | 2×202 + 58×503 | [C] A29; pós-corte (commit `e6e195b`), **não medido sob carga** |
| Validação do replay com chave viva (`REPLAY_AGE=3`) | 917 reenvios, 0 duplicatas | [C] A24 |
| Tempo de serviço dentro do gateway (run `23d`, saudável) | ~245 ms; `http_ativas` média 178, máx 1.500; `pool_esperando` 0/0 | pool e concorrência **[A]** `23d/app.csv` (máx http_ativas=1.500 ✓; pool 0/0 ✓; minha média sobre o arquivo inteiro dá 180,5 — o 178 é janela de carga); o 245 ms é média na janela de carga [C], a média do arquivo inteiro é 136,3 |
| Idem, degradado (run `23e`) | serviço ~2.523 ms; `pool_esperando` média 139/máx 914; `http_ativas` média 1.058 | **[A]** `23e/app.csv`: 138,7/914 ✓ e 1.058,0 ✓; o 2.523 ms é janela de carga [C] (arquivo inteiro: 3.922) |
| `memory_breakdown` do broker | tabela em A9 | [C], sessão de 19/08 |
| `anon`×`file` por container | tabela em A12 | [C], sessão de 19/08 |
| Trabalho de banco por transação (dist) | 8,2 buscas/tx em accounts etc. | [C] A17, `pg_stat_user_tables` em sessão |

---

## 2. Dados NÃO disponíveis, e por quê

### 2.1 Lacunas de artefato no que JÁ foi medido (recuperáveis sem rodar carga)

1. **`22g` e `22h` (replay) não têm diretório `-cliente` nesta máquina.** Os números de
   k6 citados em A24/A25 para esses runs (reenvios 24.093/28.509, `backlog_full` 10.495,
   FALHA 24.472, idade média 315,9/302,4 s) são todos [C]. *Recuperável copiando do
   notebook cliente (10.0.0.2), como foi feito para 23a–23f.*
2. **As consultas de duplicidade não estão arquivadas.** 21.547 / 43.094 /
   R$ 4.909.730,87 / 846.085 / 21.315 existem só nos consolidados. *Irrecuperável para os
   runs passados (os bancos foram destruídos por `down -v`); para runs futuros basta
   arquivar a saída do gate de duplicatas (`BACKLOG.md`, seção GATE).*
3. **Números finais pós-drenagem de `22d`, `22e`, `22a`, `22h`, `19i`:** o coletor parou
   antes da cauda/drenagem, então o valor consolidado não coincide com o último bloco do
   `tabelas.txt` (§1.1). Diferenças ≤ 0,3%; a origem exata dos valores consolidados
   (contagem manual posterior) não está arquivada. Idem `20d` (906.734 [C] vs 906.370 [A]).
4. **`23c/tabelas.txt` tem o fim contaminado** (coletor vivo por 9,5 h; último bloco =
   estado do run `23f`). O valor válido está no bloco de 02:46:06. *Nada a recuperar; usar
   o bloco certo.*
5. **O run realista de 19/08 (`2026-08-19--01-2x-realista`) perdeu todos os contadores do
   cliente** (painel web segurou o `handleSummary`; A5). `resultado-stress.json` não
   existe. *Irrecuperável.*
6. **29 dos 61 diretórios de servidor não têm `manifest-servidor.md`** (16–17/08 em parte;
   todos de `20a` em diante). Orçamento desses runs é [H]. **Runs em que nem a inferência
   se sustenta:** os 10 `*-servidor-monitor` de 02–03/08 e os runs de 01–02/08 (configuração
   mudando várias vezes por hora, sem registro por run) — não usar para nada quantitativo.

### 2.2 O que nunca foi medido (exigiria novas execuções ou instrumentação)

| ausência | por quê | coletável? |
|---|---|---|
| **Decomposição da latência por salto no dist** (cliente→gateway→fila→ledger→commit) | só existem k6 (soma tudo), `app.csv` (gateway agregado) e `updated_at−created_at` (aceitação→liquidação, N=1) | exigiria instrumentação nova (timestamps por salto ou tracing — hoje desligado por decisão); a parcela aceitação→liquidação já é coletável em reexecução via SQL |
| **Latência ponta a ponta ANTERIOR a 23/08** | a linha em `transactions` nascia na liquidação; não havia carimbo de aceitação (A28) | **irrecuperável retroativamente** — não há dado bruto que permita reconstruir |
| **Latência ponta a ponta mono×dist comparável** | a correção A28 entrou em 23/08 e **não existe run do monolito em 23/08**; além disso `updated_at` não existe no schema do mono (BACKLOG/ASSIMETRIA) | coletável em reexecução (1 coluna no schema do mono + 1 bateria) — **é a lacuna mais dura do corpus** |
| **Execuções acima de 1000 req/s** | RATE máximo em todo o corpus é 1000 (conferido nos manifestos); o "platô de 906 mil" nunca teve o teto da oferta testado — não se sabe o ponto de saturação real de nenhum dos dois | coletável em reexecução (parâmetro do k6) |
| **Execuções com múltiplas réplicas** | nunca houve 2ª instância de gateway/ledger; o 0-ZERO-G mediu consumidores dentro de UMA instância — não é escala horizontal | coletável em reexecução (compose `deploy.replicas` + rebalancear orçamento), mas fora do escopo atual |
| **Execuções no orçamento de 3.000 MiB** | commit `e6e195b` (23/08) mudou o compose depois do último run do corte | coletável em reexecução |
| **Conflito de idempotência (mesma chave, payload diferente)** | o replay do k6 reenvia payload idêntico; a métrica `outcome_conflito` chegou a existir no perfil realista mas o único run que a exercitaria perdeu o sumário (item 5 acima) | coletável com alteração pequena no gerador; o comportamento do gateway nesse caso **não está verificado nem no código** |
| **Custo do distribuído com consumidor real de notificação** | `notification` é stub (A13); o custo está subestimado e o orçamento dele desperdiçado, simultaneamente | exigiria implementar consumidor — fora do escopo; declarar como limitação |
| **Repetições da bateria de referência e dos runs de replay** | `22c`–`22f` é 1 run por célula; `22g`/`22h` é 1 run por sistema; `23d` é único | coletável em reexecução (o custo é o tempo por run + reboot antes) |
| **Métricas de aplicação (`app.csv`) do monolito e dos runs ≤ 22/08** | `coletar-app-metrics.sh` nasceu em 23/08 e só rodou nos runs `23b`–`23f` (dist) | coletável em reexecução |

---

## 3. Achados sustentados pelos dados da seção 1

Separados por natureza. "1 run" = sem repetição; tratar como indicativo, não como estimativa.

### 3.1 Desempenho

1. **Sob 1000 rps e 2.500 MiB/4,0 CPU, as duas arquiteturas empatam em vazão.** Bateria
   22/08 pós-reboot: 906.390 (mono uni) vs 898.964–899.486 (dist uni) e 906.564 (mono
   real) vs 906.867 (dist real); amplitude total 0,8% (§1.1). Sustentado por 4 runs na
   mesma sessão com host verificado por `hostcpu.csv` — mas **1 run por célula**, sem
   repetição da bateria.
2. **A vazão do distribuído trava em ~906 mil** nas configurações #13–#16/#18 (amplitude
   0,09%, 5 runs [A]): o teto provável é a taxa oferecida, não o sistema. O que discrimina
   configurações é FALHA REAL e p95 (0 a 29.062; 59,5 a 2.273 ms), não vazão. **Nenhum dos
   dois sistemas teve seu ponto de saturação medido** (não há runs > 1000 rps).
3. **Latência mono×dist: não comparável em nenhuma execução do corpus** (A28, §1.2). O que
   se sustenta internamente: mediana do monolito estável (8,06–9,76 ms em 5 runs válidos);
   mediana de *aceitação* do distribuído estável quando saudável (5,27–6,44 ms).
4. **Custo isolado do fallback de idempotência ao banco: −16,8%** (789.249 → 656.844,
   `23d`→`23c` [A]) — 1 par de runs, com a ressalva de que `23c` sofreu throttling térmico
   (Δ=5.271) e `23d` não (Δ=53), o que pode inflar o custo aparente. **Há ainda −9,0% não
   explicados** entre 867.632 (22/08) e 789.249 (`23d`), com configuração byte-idêntica —
   causa em aberto, registrada, não atribuível ao fallback.
5. **Timeout de cliente mais longo piora o servidor:** 60 s → 154.667/151.457 contra
   208.216–856.996 a 30 s (2 runs concordantes [A]).

### 3.2 Garantia (integridade e idempotência)

6. **`sum(balance)` = R$ 5.000.000.000,00 exato em todos os runs com verificação
   registrada** — inclusive nos degradados e no run com 21.547 duplicatas. Ou seja: a
   invariante contábil global **se sustenta e não discrimina os sistemas; e é cega para
   duplicidade** (A24).
7. **Sob reenvio com chave despejada, o distribuído (pré-fix) duplica e o monolito não.**
   Mesmo estímulo, mesma sessão: dist 21.547 duplicatas / R$ 4.909.730,87 [C, com
   corroboração indireta [A] — §1.5]; mono **0** duplicatas com 28.509 reenvios [C],
   `idempotency_keys` 1:1 com `transactions` [A]. 1 run por sistema, sem repetição; os
   artefatos de cliente e das consultas não estão arquivados (§2.1). É o achado com maior
   razão efeito/evidência-arquivada do corpus: forte no mecanismo (A15/A18/A19 dão a cadeia
   causal completa, com `evicted_keys` [A] em seis runs), mais fraco em artefato bruto.
8. **O mecanismo do despejo é estrutural e recorrente:** 650–785 mil chaves despejadas por
   run de 15 min em **todos** os `redis.txt` conferidos (§1.5) — a janela real de
   idempotência do dist pré-fix era de ~3,7 min (222.798 chaves vivas ÷ ~1000/s), não os
   10 min declarados no TTL.
9. **Correção validada:** pós `UNIQUE`+fallback, zero duplicatas em todos os runs [C]
   (`23a`–`23c`), ao custo do item 4 acima.

### 3.3 Previsibilidade (dispersão entre execuções idênticas)

10. **Monolito: CV 2,0%** (874.017 / 902.388 / 907.118, 3 runs [A/M]).
11. **Distribuído mal dimensionado: fator 4,1× entre execuções byte-idênticas**
    (208.216–856.996, 4 runs [A/M]) — e a ordenação vazão×fração-de-alarme é perfeita nos
    4 pontos (A7). **Contradição interna que deve ser reportada como tal:** rep1+rep2
    (238/208 mil) sugeriam degrau sistemático entre datas; a rep3 (495 mil) desfez a
    leitura — duas execuções concordantes foram desmentidas pela terceira.
12. **Distribuído bem dimensionado: dispersão igual à do monolito** — 822.047/825.303
    (0,4%, 2 runs) e platô de 0,09% em 5 configurações vizinhas. **A10 ("o distribuído é
    imprevisível") está formalmente SUPERADO por A16** e deve entrar no artigo só como
    trajetória: a imprevisibilidade era artefato do watermark 94 MiB abaixo da demanda
    real (318 MiB medidos [C], picos de 308–318 [C/A]), não propriedade da arquitetura.
13. **O que resta de diferença estrutural é a superfície de erro:** erros de 1,3–3,6% do
    orçamento custaram −77% e −11,7% de vazão no dist (limiar + realimentação A6);
    tirar 0,05 CPU de um serviço **inerte e fora do caminho de resposta** multiplicou o
    p95 por 22 (103,8 → 2.273,4 ms, runs #16/#17/#18 [A], 1 run por célula com
    reversão confirmatória). O monolito não exibiu modo de falha equivalente em nenhum
    run do corpus.
14. **O estado do host domina qualquer comparação entre sessões:** −26,3% e −35,1% após
    hibernação, com configuração idêntica (§1.6, 2 ocorrências em sistemas/dias
    diferentes). Nenhuma comparação entre datas sem `hostcpu.csv` equivalente se sustenta —
    isso rebaixa formalmente todos os números pré-22/08 a evidência de mecanismo, não de
    magnitude.

### 3.4 Contradições e números órfãos (para não citar no artigo sem resolver)

| número | onde aparece | o que o artefato diz |
|---|---|---|
| 899.481 (`22d`) | A23/HISTORICO | coletor: 898.964; aceito+falha: 899.486 — origem dos 899.481 não localizada |
| 668.871 (`22a`) | A22/HISTORICO | coletor: 666.857 (parou antes da cauda) |
| 902.433 / 902.436 (`22h`) | A24 | coletor: 901.280 / 901.280 (idem) |
| 906.734 (`20d`) | HISTORICO #16 | coletor: 906.370 |
| expired_keys 121.704 (A15) | A15 | não localizado em nenhum `redis.txt`; o run de origem (`19l`) mostra expired = 1 |
| "226.413 expiradas" (A24) | A24 | arquivo mostra 3.615 expiradas + 222.798 vivas (soma idêntica; redação do A24 imprecisa) |
| `used_memory_peak` 50,03 MB (A15) | A15 | não arquivado (os `redis.txt` só capturam a seção Stats) |
| P-core médio "da tabela" vs média do arquivo | §6 | reconciliado: filtro `uso_p_pct>20` reproduz a tabela exatamente [A] |

Nenhuma dessas divergências muda conclusão (todas ≤ 0,3% ou de redação) — mas o artigo
deve citar o valor com procedência declarada, ou o valor [A] do coletor.

---

## 4. Lacunas para a parte teórica (afirmações SEM apoio nos dados)

O que segue **não tem nenhum experimento por trás** neste corpus e, se entrar no artigo,
tem de entrar como literatura ou trabalho futuro — nunca como resultado:

1. **Escalabilidade horizontal.** Zero execuções com mais de uma réplica de qualquer
   serviço. A única evidência tangencial (0-ZERO-G: 21 consumidores com prefetch cheio;
   mais consumidores não ajudariam **naquele modo de falha**) é intra-instância e
   específica do travamento de A6 — não autoriza nenhuma frase sobre "escalar o gateway/
   ledger horizontalmente". O corpus também não contém a premissa da escala horizontal
   (gargalo além de 1000 rps): nunca se mediu acima da taxa alvo.
2. **"O distribuído compensa quando…"** — elasticidade sob demanda variável, isolamento de
   falha parcial, deploys independentes, times independentes: nada disso foi exercitado.
   O corpus mostra o contrário do isolamento (A21: um stub estrangulado degrada o sistema
   inteiro), mas em UMA topologia com broker único — generalizar exige literatura.
3. **Escalabilidade de dados.** O "distribuído" medido compartilha um único Postgres (A27:
   distribuído de *processamento*, não de *dados*). Qualquer afirmação sobre bancos por
   serviço, sharding, consistência eventual entre stores — 100% literatura; os dados daqui
   não tocam o assunto.
4. **Tolerância a falhas e recuperação.** Nenhum experimento de crash: A4 (invariante
   sobreviveu a desligamento) foi ordenado e incidental, peso baixo declarado. Perda de
   mensagem, morte de broker, partição de rede: não medidos. O `202` sem durabilidade
   (A27) foi verificado em código, não exercitado sob falha.
5. **Custo do distribuído em produção real.** O consumidor de notificação é stub (16% do
   orçamento para nada); o custo real com consumidor de verdade é desconhecido e
   **subestimado** nos dados — declarar como limitação de validade externa.
6. **Generalização do empate de vazão.** Vale para 1000 rps, este hardware (CPU hibrida x86-64 de 12 threads (4 P-cores + 8 E-cores) com
   comportamento de boost instável), este orçamento e RTT de cabo direto. Acima disso —
   outras taxas, outros orçamentos, rede real — é extrapolação.

---

## Conferência final (regra de honestidade)

- Todo número citado tem procedência marcada [A]/[C] com caminho de arquivo; os [C] sem
  artefato bruto estão listados em §2.1 e §3.4.
- Orçamento declarado por execução (§1.1) com marca [M]/[H]; execuções sem inferência
  confiável excluídas do uso quantitativo (§2.1 item 6).
- Nenhuma afirmação de §3 usa dado fora de §1; itens de execução única estão marcados.
- Latência mono×dist declarada não comparável em todas as ocorrências (A28).
