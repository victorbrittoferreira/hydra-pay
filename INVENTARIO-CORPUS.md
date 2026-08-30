# Inventario do corpus Hydra Pay — o que existe, onde esta, e no que confiar

**Gerado em:** 23/08/2026, 22h, ao fim da bateria v4.
**Para que serve:** dar a quem for analisar os dados um mapa completo do que foi produzido em
quatro semanas de experimentos, separando **o que sustenta afirmacao** do que **nao sustenta**.

> **Regra que atravessa este documento:** nem tudo que esta em `runs/` e utilizavel. Boa parte
> foi produzida enquanto o metodo ainda estava sendo construido, com defeitos que so foram
> descobertos depois. Este inventario existe para que ninguem cite um numero contaminado
> achando que e dado.

> **Aviso sobre este repositório publicado:** de todo o material descrito abaixo, apenas os
> **seis runs da bateria final v4** (`2026-08-23k` a `2026-08-23p`, servidor + cliente) foram
> publicados, em `runs/`. As demais execuções citadas ao longo deste inventário — `23c`,
> `22g`, `19f`, `19l`, `16`, `02` e outras — existem no acervo de trabalho dos autores, mas
> não fazem parte deste repositório. Referências a elas devem ser lidas como registro do
> processo, não como arquivo consultável aqui.

---

## 1. Os documentos — o que cada um e

| arquivo | linhas | o que e | confiabilidade |
|---|---|---|---|
| `ACHADOS-PARA-O-ARTIGO.md` | ~1.950 | **35 achados numerados (A1–A35).** O material do artigo. Cada um com evidencia e caminho de arquivo. | **Alta.** Auditado em 23/08; as correcoes pendentes estao listadas na secao 5 aqui. |
| `AUDITORIA-RUNS.md` | 448 | Auditoria independente dos runs, feita por outra sessao. Aponta artefatos contaminados e numeros sem lastro. | **Alta.** E o documento que desconfia dos outros. |
| `BACKLOG.md` | 1.064 | Historico de decisoes tecnicas, hipoteses testadas e descartadas, e o bloco `PENDENTE-BATERIA`. | Media-alta. Registro cronologico; contem hipoteses **depois refutadas** — ler a data. |
| `HISTORICO-CONFIGURACOES.md` | 202 | Qual configuracao valia em cada momento. | Alta. Essencial para saber o que um run antigo estava medindo. |
| `EXPERIMENTO-CARGA-REALISTA.md` | 279 | Desenho do perfil realista v2 e o gate de validade correto. | Alta. |
| `docs/ANALISE_HYDRA_PAY_DISTRIBUTED.md` | — | Analise da arquitetura ADR-003→ADR-004 e **registro do que a tese original afirma**. | Historico. Numeros superados; ver `docs/PROTOCOLO-EXPERIMENTAL.md`, que vence em conflito. |
| `docs/PROTOCOLO-EXPERIMENTAL.md` | — | Briefing operacional. **Fonte de verdade** sobre escopo e regras. | Alta. |

---

## 2. Os dados — 168 diretorios em `runs/`, e so uma parte serve

`runs/` tem **128 MB** e **182 entradas**. Nem todos sao runs: alguns sao coletas parciais,
orfaos e monitores separados. O que existe de instrumentacao:

| artefato | em quantos diretorios | o que significa |
|---|---|---|
| `manifest.md` | 118 | metadados do run (sistema, URL, taxa, duracao) |
| `resultado-stress.json` | 78 | resumo do k6 — **a fonte de latencia do lado cliente** |
| `hostcpu.csv` | 22 | frequencia, uso por tipo de nucleo, temperatura, throttling |
| `pos-drenagem.txt` | **6** | consultas contabeis pos-drenagem — **so a bateria v4 tem** |

### 2.0 Sincronia com o notebook cliente — CONFERIDA em 24/08

Os artefatos do lado do gerador de carga ficam no notebook cliente
(`loadgen@10.0.0.2:~/hydra-pay-tests/results/`) e precisam ser copiados para ca.
**A conferencia completa foi feita em 24/08**, comparando item a item as duas listagens: as
53 entradas do cliente estao todas em `runs/`. Nada falta.

Foram copiados nessa conferencia 9 itens que tinham escapado:
`2026-08-19e--timeout60-r1`, `2026-08-19f--timeout60-r2`, `2026-08-19l--rebalance-medido`,
`valida-replay`, `valida-timeout`, `valida-v3`, `valida-v4`, e os dois logs de execucao
`_run-realista.log` (126.173 linhas) e `_run-uniforme.log` (45.945 linhas).

**Verificacao de integridade do gerador:** o `md5sum` de `cliente-carga.sh`, `k6-stress.js` e
`k6-utils-1.4.0.js` **bate byte a byte** entre o cliente e este repositorio. O codigo que
gerou a carga e o mesmo que esta versionado aqui.

`comandos/cliente-run-k6.sh` e o wrapper que roda o k6 no cliente. Vale ler para a
metodologia: container rootless, **imagem do k6 pinada por digest** (nao `:latest`, para o
conteudo nao mudar silenciosamente entre execucoes) e `--network=host` para que a rede
user-mode do rootless nao vire o teto real da carga.


**Consequencia direta:** o gate de duplicidade e a latencia ponta a ponta pelo banco **so
existem para os seis runs da bateria v4**. Runs anteriores nao podem ser auditados quanto a
duplicatas, e seus bancos foram destruidos por `down -v`.

### 2.1 As fases do projeto, em ordem

| periodo | o que era | serve para citar numero? |
|---|---|---|
| **26/07** | baseline inicial, RATE=800 | **Nao.** Ambos morreram de `OutOfMemoryError`. Serve como registro do defeito. |
| **01–03/08** | serie de afinacao do distribuido, ~30 runs | **Nao, isoladamente.** Gerador no mesmo host; k6 com `--out csv` contaminando latencia. Serve para o historico de configuracoes. |
| **04/08** | descoberta do confound de rede WiFi | Serve como achado (RTT p90 de 68 ms contra 2,5 ms de servico). |
| **16–17/08** | topologia de cabo, dois notebooks | Parcial. Aqui aparece o run de 856.996 que **nunca foi explicado**. |
| **19–20/08** | escada de carga e realocacoes de memoria | Parcial. Varios runs com **multiplas variaveis juntas** — resultado ininterpretavel por construcao. |
| **22/08** | pos-reboot, perfis uniforme e realista | Boa qualidade. Sem `pos-drenagem.txt`. |
| **23/08 (dia)** | correcao de idempotencia, redis, watermark | Boa, mas **alguns runs contaminados por throttling** (ver 5). |
| **23/08 (noite)** | **bateria v4 — o corpus fechado** | **Sim. E o material principal.** |

---

## 3. O corpus principal: bateria v4 (6 runs, 23/08)

Perfil `realista v2`, 1000 req/s em modelo aberto, 15 min, gerador em maquina separada por
cabo direto. Config congelada: gateway 890/0,8 · ledger 680/0,9 · notification 415/0,2 ·
rabbitmq 370/0,7 · postgres 450/1,2 · redis 195/0,2 · watermark 310 MB · **teto de admissao
desligado**. Orcamento identico nos dois: 4,0 CPU e ~3 GB.

| run | sistema | diretorios | tx | duplicatas | falha real |
|---|---|---|---|---|---|
| r1 | mono | `2026-08-23k--v4-mono-r1-{servidor,mono-cliente}` | 878.799 | 0 | 0 |
| r2 | mono | `2026-08-23m--v4-mono-r2-{servidor,mono-cliente}` | 878.978 | 0 | 0 |
| r3 | mono | `2026-08-23o--v4-mono-r3-{servidor,mono-cliente}` | 880.143 | 0 | 0 |
| r1 | dist | `2026-08-23l--v4-dist-r1-{servidor,dist-cliente}` | 761.729 | 0 | 41.038 |
| r2 | dist | `2026-08-23n--v4-dist-r2-{servidor,dist-cliente}` | 774.432 | 0 | 39.145 |
| r3 | dist | `2026-08-23p--v4-dist-r3-{servidor,dist-cliente}` | 789.287 | 0 | 40.706 |

**Todos os seis passaram os gates de integridade:** invariante `5.000.000.000,00` exata, zero
duplicatas, zero conta com partida dobrada divergente, zero dinheiro movido em transacao
recusada, zero restart, zero OOM.

### 3.1 Onde esta cada coisa

- **`<run>-servidor/pos-drenagem.txt`** — **fonte canonica.** Contagem e duplicidade, status,
  invariante, partida dobrada, dinheiro em recusadas, latencia ponta a ponta (dist), hot
  wallet, restart/OOM, redis.
- `<run>-servidor/hostcpu.csv` — freq por tipo de nucleo, uso, temperatura, throttling.
- `<run>-servidor/stats.csv` — CPU e RAM por container.
- `<run>-servidor/broker.csv` — memoria do RabbitMQ, alarme, conexoes bloqueadas *(so dist)*.
- `<run>-servidor/fila.csv` — profundidade da fila, taxa de publicacao e consumo *(so dist)*.
- `<run>-servidor/app.csv` — pool Hikari e `http.server.requests`.
- `<run>-*-cliente/resultado-stress.json` — **fonte da latencia do monolito** (ver A33).
- `<run>-*-cliente/k6-stdout.txt` — bloco de desfechos.
- `runs/2026-08-23p--v4-dist-r3-servidor/latencia-percentis-completos.txt` — **o unico p99
  que existe** no corpus inteiro.

---

## 4. As lacunas — o que NAO existe e nao e recuperavel

1. **p99 de cinco dos seis runs.** So `23p` tem. Os bancos dos demais foram destruidos por
   `down -v`; o k6 rodou com `summaryTrendStats` padrao (sem p99) e `NO_CSV=1` (sem dado
   bruto). Ver A34.
2. **Latencia ponta a ponta do monolito pelo banco.** Nao ha `updated_at` no schema. **Mas a
   medida existe pelo k6** — o monolito e sincrono, entao `http_req_duration` **e** a latencia
   ponta a ponta. Ver A33; foi um erro meu ter declarado que nao existia.
3. **Gate de duplicidade dos runs anteriores a v4.** So a v4 tem `pos-drenagem.txt`.
4. **Registro de recusas por saldo no monolito.** Ele nao grava linha em `transactions`; o
   distribuido grava como `INSUFFICIENT_FUNDS`. Comparacao de contagem de linhas entre os dois
   exige esse ajuste.
5. **Separacao entre capacidade e penalidade termica** no distribuido (A32). Custaria dois
   runs com `no_turbo=1`.
6. **Comportamento com mais de uma instancia** e **sob falha de servico.** Nunca testados.

**Acrescentadas pela consolidacao independente (24/08) — ver `CONSOLIDACAO-TCC.md` §6:**

7. **Custo isolado do fallback de idempotencia** (A25): a unica medicao esta contaminada por
   throttling assimetrico; magnitude em aberto.
8. **O distribuido "com backpressure" nunca foi medido em bateria repetida.** A v4 rodou com
   admissao desligada e `backlog_full` = 0 — o modo de falha medido e a espera de 30 s, nao a
   recusa informada.
9. **A correcao do A31 nao foi exercitada.** As `PENDING` orfas nao aparecem na v4 porque o
   caminho que as gerava (`backlog_full`) nunca disparou. A correcao segue **nao testada**.
10. **A decomposicao da CPU fora dos cgroups** (kernel de rede x runtime do Docker) nao e
    separavel com os dados atuais — e e ~42% do consumo de host do distribuido (A32).
11. **A proporcao do `FALHA REAL` que liquidou** so e conhecida agregada (~11 mil de ~40 mil,
    A36). Por requisicao o cliente nao tem como saber, e o corpus nao tem endpoint de consulta
    que feche o ciclo.
12. **Nada acima de 1000 rps.** Nenhum run do corpus inteiro usou taxa maior.
13. **A v4 nao e comparavel em nivel absoluto as baterias anteriores:** e a unica medicao do
    orcamento de 3.000 MiB; as historicas usaram 2.500 MiB. Comparar mistura orcamento, perfil
    e correcoes.

---

## 5. Contaminacoes conhecidas — nao citar sem ressalva

| item | problema | onde |
|---|---|---|
| `runs/2026-08-23c--*/tabelas.txt` | coletor ficou vivo 9,5 h; o arquivo mistura periodos. Valor correto: **656.844**, no bloco de 02:46:06 | apontado pela auditoria |
| 5 numeros em `ACHADOS` (899.481, 668.871, 902.433/436, 906.734) | vieram de consulta ao vivo, **sem artefato em arquivo** | auditoria |
| A15: `expired_keys` 121.704 e `used_memory_peak` 50,03 MB | **nao localizaveis** em nenhum arquivo | auditoria |
| A24: "226.413 expiradas" | impreciso; o arquivo mostra 3.615 expiradas + 222.798 vivas | auditoria |
| **A25: custo do fallback (−17%)** | comparacao contaminada por throttling — `23c` teve 5.271 eventos e `23d` teve 53. **A magnitude nao esta medida.** | auditoria |
| runs de 01–03/08 | gerador no mesmo host + `--out csv` contaminando latencia acima de 400 rps | A-do-csv, A-do-wifi |
| runs de 19–20/08 | varias variaveis mudadas por run | handoff, licao 1 |
| runs pos-hibernacao | −26% (mono) e −35% (dist) com config identica | A22, A26 |

---

## 6. As nove regras de leitura que ja produziram erro nesta serie

1. **`throttle_pkg` e acumulado desde o boot.** Sempre o delta. Ler o absoluto ja gerou
   "8.263 eventos" onde havia 53.
2. **Recortar a janela de carga** antes de qualquer media. Coletores rodam antes e depois;
   amostras ociosas ja produziram leitura errada de −30%.
3. **`docker stats` reporta % de UM nucleo**, nao da cota. Normalizar por `cota x 100`.
4. **Contador acumulado exige duas leituras.** Uma leitura unica logo apos subir o container
   ja reportou 33% onde eram 0,1%.
5. **`sum(balance)` correto nao prova integridade.** Passou num run com 21.547 duplicatas e
   R$ 4,9 milhoes movidos indevidamente. **O gate e a contagem de duplicatas.**
6. **`http_req_failed` nao serve no perfil realista** — 409 e 503 sao respostas corretas. O
   numerador do gate e `FALHA REAL` (sem resposta ate o timeout).
7. **Antes de declarar que algo nao foi medido, conferir todas as fontes de coleta**, nao so a
   que estava em uso. Ver A33.
8. **Ao filtrar por valor categorico, imprimir antes os valores distintos da coluna**
   (`cut -d, -f<n> | sort | uniq -c`). Um filtro `== 'true'` contra um arquivo que grava
   `True` devolve zero, e zero parece resultado. Ver A37 — custou uma conclusao errada.
9. **Nunca tratar listagem truncada como conjunto completo.** Em 23/08 conferi o que faltava
   copiar do cliente com `ls | tail -25` e conclui que estava tudo la — o corte escondia 9
   itens. Para conferir completude, comparar as duas listagens **inteiras**
   (`comm -23 <(sort remoto) <(sort local)`), nunca olhar uma amostra.

---

## 7. Dois fatores que inclinam o experimento a favor do distribuido

Precisam estar em qualquer conclusao, porque **fortalecem** o resultado desfavoravel a ele:

1. **O distribuido foi afinado dezenas de vezes; o monolito, praticamente nunca.**
2. **O `notification` e um stub** que consome orcamento do distribuido para gravar log que o
   nivel de log suprime (A13).
