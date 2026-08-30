# runs/ — evidências das medições

Cada execução ("run") produz **dois** diretórios com o mesmo rótulo, um por máquina:

- `<rotulo>-<sistema>-servidor` — coletado na máquina que hospeda os containers.
- `<rotulo>-<sistema>-cliente` — coletado na máquina que gera a carga (k6).

O rótulo codifica data, sequência e cenário: `2026-08-23p--v4-dist-r3` é o terceiro
repeat (`r3`) do distribuído na bateria v4, executado em 23/08.

## O que está publicado

Somente a **bateria v4** — seis runs, alternando os dois sistemas, três repetições cada:

| rótulo | sistema | repetição |
|---|---|---|
| `2026-08-23k--v4-mono-r1` | monolito | 1 |
| `2026-08-23l--v4-dist-r1` | distribuído | 1 |
| `2026-08-23m--v4-mono-r2` | monolito | 2 |
| `2026-08-23n--v4-dist-r2` | distribuído | 2 |
| `2026-08-23o--v4-mono-r3` | monolito | 3 |
| `2026-08-23p--v4-dist-r3` | distribuído | 3 |

Todos com perfil `realista`, 1000 req/s nominais, 15 minutos, e os gates de integridade
passando (invariante contábil exata, zero duplicatas, zero partidas dobradas divergentes,
zero restart, zero OOM).

As execuções anteriores — cerca de 170 diretórios produzidos enquanto o método ainda estava
sendo construído — **não** foram publicadas. Os documentos de análise as citam pelo rótulo;
essas citações são registro do processo, não arquivos consultáveis aqui. Ver o aviso no
topo de `INVENTARIO-CORPUS.md`.

## Arquivos do lado servidor

| arquivo | conteúdo |
|---|---|
| `stats.csv` | `docker stats` a cada 5 s: CPU, memória, rede e I/O por container |
| `app.csv` | métricas do actuator: conexões HTTP ativas, pool JDBC, fila de espera, GC |
| `db.csv` | conexões e atividade do Postgres |
| `hostcpu.csv` | frequência e uso por núcleo (P e E separados), temperatura e contadores de throttling do **host** — é o que revela custo fora dos cgroups |
| `eventos.csv` | eventos do Docker durante o run (restart, health, OOM) |
| `tabelas.txt` | amostragem periódica das contagens de tabela durante o run |
| `pos-drenagem.txt` | **estado final do banco**, uma única coleta feita depois da drenagem confirmada: contagem, duplicidade, invariante contábil, percentis de latência ponta a ponta |
| `fila.csv` | (só dist) profundidade da fila RabbitMQ ao longo do tempo |
| `broker.csv` | (só dist) memória do broker, alarme de watermark e conexões bloqueadas |
| `redis.txt` | (só dist) seção `Stats` do `INFO` do Redis |
| `latencia-percentis-completos.txt` | (só em `23p`) percentis até p99,9 — **o único p99 de todo o corpus** |

## Arquivos do lado cliente

| arquivo | conteúdo |
|---|---|
| `manifest.md` | parâmetros do run: sistema, URL, taxa, duração, perfil e todas as variáveis de carga |
| `k6-stdout.txt` | saída completa do k6, incluindo a tabela final de métricas |
| `resultado-stress.json` | resumo do k6 em JSON, com as métricas customizadas (`outcome_*`, retentativas, duração hot × cold) |

## Como ler sem se enganar

1. **A janela importa.** Os coletores começam antes e param depois da carga. Médias sobre o
   arquivo inteiro incluem ocioso e não são comparáveis a médias sobre a janela de carga.
2. **`tabelas.txt` não é o estado final.** Ele amostra a cada 30 s e para antes de a
   drenagem terminar. O número final está em `pos-drenagem.txt`.
3. **`http_req_duration` mede coisas diferentes nos dois sistemas.** No monolito o 201 sai
   depois da liquidação; no distribuído o 202 sai no aceite, e a liquidação acontece
   depois. Ver A33 em `ACHADOS-PARA-O-ARTIGO.md`.
4. **Os IPs foram substituídos** por `10.0.0.1` (servidor) e `10.0.0.2` (cliente) na
   publicação. Os números de medição não foram tocados.
