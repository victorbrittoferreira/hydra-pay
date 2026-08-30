# Hydra Pay

Duas implementações do **mesmo motor de pagamentos**, construídas para serem comparadas sob
carga: uma síncrona e monolítica, outra assíncrona e distribuída. É o artefato experimental
de um trabalho de conclusão de curso sobre desempenho e resiliência em arquiteturas de
pagamentos instantâneos, no modelo do SPI/PIX.

O repositório traz os dois sistemas, o ferramental de medição, as evidências da bateria
final de testes e os documentos de análise que sustentam cada número.

---

## As duas arquiteturas

| | **monolito** | **distribuído** |
|---|---|---|
| containers | app + Postgres | gateway + ledger + notification + Postgres + RabbitMQ + Redis |
| resposta ao cliente | `201`, **depois** de liquidar | `202`, no **aceite**; liquida depois |
| porta da aplicação | 8082 | 8081 |
| porta do actuator | 9092 | 9091 |
| orçamento | 4,0 CPU / 3.000 MB | 4,0 CPU / 3.000 MB |

O orçamento de CPU e memória é **idêntico** nos dois, repartido entre mais containers no
distribuído. Mesma base de código de domínio, mesmas regras de negócio, mesmo esquema de
banco: a arquitetura é a única variável relevante.

### O contrato

```
POST /payment
Idempotency-Key: <chave única por requisição>
Content-Type: application/json

{
  "debitAccountId":  "00000001-1111-1111-1111-111111111111",
  "creditAccountId": "00000002-1111-1111-1111-111111111111",
  "amount": 125.50,
  "currency": "BRL"
}
```

O monolito responde `201 Created` só depois de travar as duas contas, debitar, creditar e
escrever as duas partidas do razão — tudo numa transação. O distribuído responde `202
Accepted` assim que reivindica a chave de idempotência e o broker confirma a publicação; a
liquidação acontece depois, no `ledger`, fora da requisição HTTP.

**Essa diferença é a comparação**, não um detalhe de implementação. Ela também é a
armadilha: os dois `201`/`202` não medem a mesma coisa, e comparar as latências lado a lado
sem essa ressalva produz uma conclusão errada. Ver o achado **A33** em
`ACHADOS-PARA-O-ARTIGO.md`.

### A base e a invariante

50.000 contas × R$ 100.000,00. Em qualquer instante, antes ou depois de qualquer carga:

```
sum(balance) = 5.000.000.000,00
```

Dinheiro não é criado nem destruído por transferência. Essa soma não é um resultado do
experimento — é o **gate de validade** dele. Run cuja invariante não fecha exatamente é run
descartado, não run com ressalva.

---

## O que foi medido

Bateria final: seis execuções alternando os dois sistemas, três repetições cada, 1000 req/s
nominais por 15 minutos, com o gerador de carga numa **máquina separada** ligada por cabo —
para que o k6 não dispute CPU com o sistema sob teste.

| run | sistema | transações registradas | das quais liquidadas | duplicatas | invariante | contas divergentes |
|---|---|---|---|---|---|---|
| `23k` r1 | monolito | 878.799 | 878.799 | 0 | exata | 0 |
| `23m` r2 | monolito | 878.978 | 878.978 | 0 | exata | 0 |
| `23o` r3 | monolito | 880.143 | 880.143 | 0 | exata | 0 |
| `23l` r1 | distribuído | 761.729 | 738.992 | 0 | exata | 0 |
| `23n` r2 | distribuído | 774.432 | 751.505 | 0 | exata | 0 |
| `23p` r3 | distribuído | 789.287 | 765.712 | 0 | exata | 0 |

As duas colunas diferem no distribuído porque ele **grava** a transação recusada por saldo
insuficiente (`INSUFFICIENT_FUNDS`), enquanto o monolito recusa antes de gravar. É assimetria
de registro, não de comportamento — está anotada nos documentos de análise e no `BACKLOG.md`
como item a corrigir. A dispersão citada abaixo é sobre a coluna de registradas.

Fonte: `runs/<rótulo>-servidor/pos-drenagem.txt`, coletado depois da drenagem confirmada da
fila. Zero restart e zero `OutOfMemoryError` em todos os seis.

O monolito repetiu-se dentro de **0,15%** entre as três execuções; o distribuído, dentro de
3,6%.

**Os números de desempenho não estão neste README.** Estão nos documentos de análise, cada
um com o caminho do artefato que o sustenta — é o critério declarado do trabalho: nenhuma
afirmação sem experimento rastreável.

---

## Por onde começar

**Quer rodar:** `RUNBOOK.md`.

**Quer entender o experimento:** `docs/PROTOCOLO-EXPERIMENTAL.md` — escopo, regras, protocolo
de execução e critérios de validade de um run. É a fonte de verdade operacional; os outros
documentos o citam por número de seção.

**Quer os resultados:**

| documento | o que é |
|---|---|
| `ACHADOS-PARA-O-ARTIGO.md` | os 38 achados (A1–A38), cada um com evidência e caminho de arquivo |
| `CONSOLIDACAO-TCC.md` | verificação independente dos achados contra os artefatos brutos, incluindo os que **não** se sustentaram |
| `AUDITORIA-RUNS.md` | auditoria de procedência: quais números têm artefato e quais são citação sem fonte |
| `INVENTARIO-CORPUS.md` | mapa do corpus e no que confiar; as regras de leitura que evitam citar número contaminado |
| `HISTORICO-CONFIGURACOES.md` | qual configuração valia em cada momento — essencial para saber o que um run antigo mediu |
| `EXPERIMENTO-CARGA-REALISTA.md` | desenho do perfil de carga realista (hot wallet, reenvio, recusa por saldo) |
| `BACKLOG.md` | decisões técnicas, hipóteses testadas e as **refutadas** — ler pela data |
| `runs/` | as evidências brutas. Ver `runs/LEIA-ME.md` |

Vale destacar: `CONSOLIDACAO-TCC.md` registra achados que a verificação **derrubou** ou
enfraqueceu, e `AUDITORIA-RUNS.md` aponta números citados sem artefato localizável. Isso é
proposital. Um corpus que só guarda o que deu certo não permite auditoria.

---

## Estrutura

```
hydra-pay-monolith/        sistema síncrono (app + Postgres)
hydra-pay-distributed/     sistema assíncrono (gateway, ledger, notification, broker, cache)
docs/                      protocolo experimental, ADRs e documentação de arquitetura
runs/                      evidências da bateria final
estado-congelado/          cópia exata da configuração de uma execução de referência

cliente-carga.sh           orquestra a carga na máquina cliente
comandos/cliente-run-k6.sh executa o k6 em container sem privilégio
k6-stress.js               script de carga (perfis uniforme e realista)
k6-baseline.js             script de carga leve

servidor-preparar.sh       sobe o ambiente limpo na máquina servidora
monitor-mono.sh            coletor durante o run (monolito)
monitor-dist.sh            coletor durante o run (distribuído)
coletar-app-metrics.sh     coletor de métricas do actuator
coletar-pos-drenagem.sh    estado final do banco, depois da drenagem
servidor-coletar.sh        empacota logs, inspect e gates ao fim do run
check-contabil.sql         consultas de integridade contábil
analisar-degradacao.py     acha o momento de degradação sustentada num CSV do k6
```

Alguns scripts na raiz (`run-stress.sh`, `run-baseline.sh`, `run-baseline_old.sh`,
`loadtests/`) são de uma fase anterior, em que carga e containers dividiam a mesma máquina.
Estão marcados como obsoletos no próprio cabeçalho e ficam como referência histórica.

---

## Aviso sobre credenciais

Os composes usam `hydra/hydra` (Postgres) e `guest/guest` (RabbitMQ). São defaults de
desenvolvimento local de um ambiente que só escuta na máquina do experimento, documentados
em `docs/HYDRA-PAY-DISTRIBUTED-RUNBOOK.md`. Não use esta configuração exposta a uma rede
não confiável.

Os endereços que aparecem em scripts, documentos e manifestos (`10.0.0.1` para a máquina
servidora, `10.0.0.2` para a cliente) são placeholders da topologia — substitua pelos seus.

---

## Licença

MIT. Ver `LICENSE`.
