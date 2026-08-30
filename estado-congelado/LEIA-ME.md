# Estado congelado — configuração #18 do distribuído (20/08/2026)

**Para que serve:** rollback rápido e base para escrever o TCC. Estes arquivos são cópia
exata do que produziu o run `2026-08-20f--notif02` (#18) — **melhor cauda de toda a série**
e vazão empatada com o melhor.

> Atualizado de #16 para #18 em 20/08 03:35. O #16 (`2026-08-20d`) teve FALHA REAL = 0 mas
> p95 de 103,8 ms; o #18 tem 85 falhas e p95 de **83,6 ms**, com p90 de 52,6 ms. A troca vale
> porque #18 também isolou a causa do colapso do #17 (ver A21).

## Como restaurar

```bash
cd $REPO_DIR
cp estado-congelado/dist-docker-compose.yml hydra-pay-distributed/docker-compose.yml
cp estado-congelado/dist-rabbitmq.conf      hydra-pay-distributed/rabbitmq.conf
cp estado-congelado/dist-application.yml    hydra-pay-distributed/src/main/resources/application.yml
cp estado-congelado/mono-docker-compose.yml hydra-pay-monolith/docker-compose.yml
```

## O que esta configuração entregou

| | distribuído #18 | monolito (média de 3) |
|---|---|---|
| transações em 15 min | **906.590** | 894.508 |
| FALHA REAL | **85** | 130 – 32.880 |
| `dropped_iterations` | **912** | 383 – 2.746 |
| `backlog_full` | **0** | — |
| mediana | **5,4 ms** | 8,9 ms |
| **p90** | **52,6 ms** | 25,6 – 164,3 ms |
| **p95** | **83,6 ms** | 115,4 – 1.659 ms |
| alarme do broker | **nunca disparou** | — |
| `sum(balance)` | **exato** | exato |
| restart / OOM | zero | zero |

**Zero falhas reais** — nenhum outro run do projeto conseguiu isso, em nenhuma das duas
arquiteturas.

## A configuração, número a número

| serviço | RAM | CPU |
|---|---|---|
| gateway | 855M | 0,80 |
| ledger | 610M | **0,90** |
| notification | 385M | **0,20** |
| rabbitmq | 290M | 0,80 |
| postgres | 250M | **1,10** |
| redis | 110M | **0,20** |
| **total** | **2500 MiB** | **4,00** |

**O `notification` com 0,20 é inegociável** — com 0,10 o p95 vai a 2,3 s (A21).

Outros parâmetros que fazem parte do resultado:

- `vm_memory_high_watermark.absolute = 270MB` (257,5 MiB) — **crítico**, ver A11
- `redis --maxmemory 80mb --maxmemory-policy allkeys-lru`
- `hydra.redis.idempotency-ttl: PT5M`
- `synchronous_commit=on` nos dois postgres (T-07)
- `spring.threads.virtual.enabled: true` nos dois

## Alternativa: a melhor CAUDA foi outra (#13)

Se o critério for latência em vez de confiabilidade, a configuração #13 teve p90 de 33,9 ms
e p95 de 59,5 ms (contra 60,5 e 103,8 desta), com 178 FALHA REAL. A diferença entre as duas é
só de CPU:

| | #13 | #16 (esta) |
|---|---|---|
| postgres | 0,9 | 1,0 |
| rabbitmq | 0,9 | 0,80 |
| ledger | 1,0 | 1,10 |
| notification | 0,2 | 0,15 |
| redis | 0,2 | 0,15 |

A memória é idêntica nas duas, exceto redis (85 → 90) e rabbitmq (316 → 310).

## O que NÃO está resolvido nesta configuração

1. **A18 — idempotência exposta.** 743.323 chaves despejadas do redis, `expired_keys = 0`
   (nenhuma chave sequer chega ao TTL). A tabela `idempotency_keys` do postgres fica vazia e
   `transactions` não tem `UNIQUE` na chave. Um reenvio após o despejo vira pagamento novo.
2. **A6 — parada auto-sustentada.** O acoplamento (consumir exige publicar) continua no
   código; só não dispara porque o watermark está bem dimensionado.
3. **A17 — trabalho de banco não explicado.** 8,2 buscas de índice em `accounts` por
   transação, contra as 2 esperadas do duplo `FOR UPDATE`.

Commit de referência: ver `git log` na data. **Nada disto está commitado ainda.**

---

## AVISO acrescentado em 22/08 — o estado da máquina domina

Os números acima foram medidos em 19–20/08. Em 22/08, com **esta mesma configuração** e após
um resume de hibernação, o distribuído entregou **835.779** (−7,8%) e o monolito **668.871**
(−26,3%). Nada de software mudou.

Causa medida: throttling por limite de **potência** (409 eventos a 58 °C), com governor em
`performance`. Recuperável alternando o governor para `powersave` e de volta.

**Antes de usar esta configuração como referência**, reinicie a máquina e confira o
`hostcpu.csv` (frequência por P-core/E-core, temperatura, throttling) do run. Ver **A22** em
`ACHADOS-PARA-O-ARTIGO.md`.
