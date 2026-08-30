# Achados com valor de resultado — material para o artigo

Registro contínuo dos achados que **não** são detalhe de operação: coisas medidas que
sustentam afirmação no texto. Cada entrada traz o número, onde ele está, e o que ele
permite (e o que **não** permite) concluir.

Regra desta pasta: nada entra aqui sem arquivo de evidência. Se não foi medido, não se
escreve — nem como estimativa.

---

## A1. O acoplamento watermark ↔ tamanho do container (19/08)

**Achado:** num broker que não é container-aware, o limite de memória do container e o
watermark de flow control não são dois parâmetros independentes. Mexer em um sem o outro
troca backpressure ordenado por morte por OOM — ou, no caso medido, por oscilação.

O `rabbitmq.conf` do projeto já documentava a regra ("o watermark tem de acompanhar o
tamanho do container"). O commit `331fd5c` reduziu o container de **333M para 300M** e
deixou o watermark em **235MB (224,1 MiB)**. A margem entre o watermark e o limite do
cgroup caiu de **~51 MiB para ~18 MiB** — sem que nenhuma linha do arquivo de configuração
do broker fosse tocada.

Consequência medida nos dois runs seguintes:

| | container 300M | equivalente em 333M |
|---|---|---|
| pico uniforme | 274,5 MiB = **91,5%** | 82,4% |
| pico realista | 282,7 MiB = **94,2%** | 84,9% |
| transições do alarme (uniforme) | **14** | 6 no melhor run do projeto |
| transições do alarme (realista) | **44** | — |

**Por que isso vale para o artigo:** é um caso concreto de acoplamento implícito entre
configuração de orquestrador (cgroup) e configuração de aplicação (watermark). O sistema
não avisa: o broker segue reportando "no alarms" até cruzar o próprio limiar interno, e a
única evidência do desalinhamento é o alarme começar a piscar. Ver A2 para por que piscar
é pior que ligar.

**Evidência:** `hydra-pay-distributed/rabbitmq.conf` (notas de 03/08 e 17/08),
`runs/2026-08-19--uniforme-dist-controle-dist-servidor/`,
`runs/2026-08-19--01-2x-realista-dist-dist-servidor/manifest-servidor.md`.

---

## A2. Realocar memória "por volatilidade medida em cruzeiro" piorou o sistema (19/08)

**Achado:** dimensionar folga de memória pela variabilidade observada em regime estável
levou à decisão errada, e o erro foi medido, não deduzido.

A regra aplicada em `331fd5c` deu ao postgres margem de 2σ (~72 MiB) por ele ser volátil, e
retirou 33 MiB do broker por ele parecer folgado em cruzeiro. Run de controle, mudando
**apenas** os limites:

| | limites antigos | limites de `331fd5c` |
|---|---|---|
| transações em 15 min | **856.996** | 712.850 |
| p95 | **582,6 ms** | **11.362 ms** |

**−16,8% de vazão e p95 19× pior.**

**A explicação:** as duas folgas não são a mesma coisa. A volatilidade do postgres é pico
de checkpoint — trabalho que ele absorve sem prejuízo ao cliente. A folga do broker é
**estrutural**: é ela que separa o flow control do OOM-kill. A regra deu margem a quem
tolerava aperto e tirou de quem não tolerava.

**Generalização defensável:** variância observada em regime estável não mede a *consequência*
de faltar memória. Dois serviços com o mesmo desvio-padrão podem ter custos de exaustão
completamente diferentes — um degrada, o outro morre.

**Evidência:** `runs/2026-08-19--uniforme-dist-controle-dist-servidor/manifest-servidor.md`.

---

## A3. O T-05 sustentou a maior contenção já produzida no projeto (19/08)

Perfil realista, 5 contas concentrando 20,2% do fluxo (31.192 créditos em 154.215
transações): desvio **0,00** nas cinco linhas mais disputadas, `sum(balance)` exato e
**`deadlocks = 0`**. A ordem determinística de travamento por UUID se sustentou sob
contenção real.

**Ressalva honesta, e ela importa:** a contenção medida foi **fraca** — `esperando_lock > 0`
em apenas 12 de 617 amostras, máximo de 7. O resultado prova que o locking não introduz
deadlock, mas **não** prova robustez sob contenção severa, porque contenção severa não foi
atingida. Item 5 do backlog (calibrar o estímulo) existe por isso.

**Evidência:** `runs/2026-08-19--01-2x-realista-dist-dist-servidor/manifest-servidor.md` §1 e §3.

---

## A4. A invariante contábil atravessou um desligamento (19/08, incidental)

Após as duas máquinas serem desligadas e religadas com a stack no ar e a fila em memória, o
banco preservou as 712.850 transações do run de controle com
`sum(balance) = 5.000.000.000,00` sobre 50.000 contas.

**Peso da evidência:** baixo, e deve ser declarado assim. Não foi um teste de crash —
o desligamento foi ordenado, e `synchronous_commit=on` (T-07) prevê exatamente isso. Vale
como observação incidental de que a durabilidade configurada se comporta como esperado,
**não** como experimento de recuperação de falha.

---

## A5. Instrumentação que interfere na medição — segundo caso, mecanismo isolado (19/08)

O projeto já tinha um caso documentado de **observador que altera o observado**: com
`--out csv`, a partir de RATE=400 o k6 gravava centenas de MB durante a própria medição e o
run degradava com o servidor ocioso — 2,30% de falha viraram 0,00% apenas removendo o
output, com o sistema idêntico.

O segundo caso é diferente e mais sutil: o painel web do k6 não corrompeu a medição, ele a
**apagou**. O run realista de 19/08 perdeu todos os contadores do lado cliente.

A causa foi isolada por experimento controlado, e **não** é o que se supôs de início. Não é
o painel: é um **browser conectado no instante em que o teste termina**. O k6 só encerra
depois de fechar o servidor do painel, e uma conexão viva no stream de eventos o mantém de
pé indefinidamente — com o `handleSummary()` nunca executando.

| condição | saída do k6 | sumário |
|---|---|---|
| sem browser conectado | `exit=0` | **gravado** |
| conexão segurada em `/events` | `exit=124` (travou) | **perdido** |

Reproduzido com script trivial de 8 s e `curl -sN .../events`, idênticos em tudo o mais.

**Por que vale para o artigo:** as duas falhas têm a mesma forma — a ferramenta de
observação participa do sistema observado — mas atacam pontos diferentes: uma contamina o
dado, a outra impede que ele exista. E a segunda depende de um fator externo ao comando
executado (alguém com uma aba aberta), o que a torna **não reprodutível a partir do
registro do run**. Daí a decisão de gravar `dashboard: 0|1` no manifesto: sem esse campo,
nenhuma análise posterior conseguiria explicar por que um run perdeu o sumário.

**Evidência:** `cliente-carga.sh` (comentário do bloco `DASHBOARD`), medição desta sessão.

## A6. Parada auto-sustentada: consumir exige publicar (19/08) — o achado mais forte da sessão

**Achado:** na arquitetura assíncrona, o consumidor da fila de comandos também é um
**publicador** — ele emite a notificação dentro da própria thread do listener. Quando o
alarme de memória do broker dispara, o RabbitMQ bloqueia conexões que publicam, e o
consumidor para. A fila deixa de drenar, a memória não cai, e **o alarme não se desliga
sozinho**.

```java
// PaymentCommandListener.handle(), linhas 35-64
SettlePaymentResult result = settlePaymentUseCase.handle(settleCommand);  // trabalho no banco
rabbitTemplate.convertAndSend(notificationQueue, notification, ...);      // PUBLICA aqui
```

Consumir exige publicar; publicar está bloqueado. O sistema não sai disso por conta própria.

**Assinatura medida — é de bloqueio, não de saturação:**

| | `00:54` (sem gatilho) | run de 19/08 (com gatilho) |
|---|---|---|
| alarme do broker ON | 5,6% do run | **71,5%** |
| conexões bloqueadas = 6 (todas) | 15 de 339 amostras | **124 de 228** |
| fila `ready` máx | 1.247 | **19.950** (= `x-max-length`) |
| deliver médio | 901/s | **341/s** |
| CPU média do ledger | 33,9% | **15,9%** |
| CPU média do postgres | 38,2% | **17,2%** |
| postgres: `esperando_lock` | — | **0 em 223 de 223 amostras** |
| transações | 856.996 | **238.622** |

O que sustenta a leitura: ledger e postgres **ociosos**. Se fosse saturação, estariam no
teto. O trabalho não chegava até eles.

**Por que vale para o artigo:** é um defeito de acoplamento que só aparece sob backpressure,
e que a arquitetura síncrona não pode ter por construção — não há broker entre receber e
liquidar. O ponto não é "fila é ruim": é que o mecanismo de proteção do broker (flow
control) assume que produtores e consumidores são papéis separados, e o código viola essa
premissa sem que nada no framework avise. O custo aparece só quando o alarme dispara, isto
é, exatamente quando a proteção deveria estar ajudando.

**Evidência:** `runs/2026-08-19b--uniforme-pos-revert-dist-servidor/manifest-servidor.md` §4,
`broker.csv`, `fila.csv`, `stats.csv`, `db.csv`;
`hydra-pay-distributed/src/main/java/io/hydra/distributed/infrastructure/messaging/PaymentCommandListener.java`.

---

## A7. Com configuração idêntica, a vazão varia por fator 4 — e o que a controla é o alarme (19/08)

Quatro runs uniformes, 1000 rps, 15 min, **configuração byte-idêntica** (conferida por
`git diff` contra o commit `1c2594c`; só um comentário difere):

| run | transações | alarme ON | transições | mediana | p95 |
|---|---|---|---|---|---|
| `00:54` 16/08 | **856.996** | **5,6%** | 6 | 5,4 ms | 582,6 ms |
| rep3 19/08 | 495.310 | 44,8% | 20 | 34,5 ms | 30.000 ms |
| rep1 19/08 | 238.622 | 71,5% | 44 | 5.830 ms | 30.000 ms |
| rep2 19/08 | 208.216 | 76,1% | 44 | 7.245 ms | 30.000 ms |

**A ordenação é perfeita:** quanto maior a fração do run com o alarme de memória ligado,
menor a vazão — sem uma inversão em quatro pontos. O mesmo vale para as transições do alarme
(6 → 20 → 44 → 44) e para a fração de amostras com as 6 conexões bloqueadas
(4,4% → 38,0% → 54,4% → 55,4%).

**O que isto estabelece:**

1. A realocação de memória **não** era a causa dos −16,8% atribuídos a ela em 19/08. A
   configuração que produziu 856.996 produziu também 208.216. A atribuição estava errada, e
   só apareceu porque a reversão foi testada em vez de assumida.
2. A variável que governa o resultado não é nenhum dos limites de memória: é **se e quando o
   broker cruza o watermark** e entra na parada descrita em A6. É um evento de limiar, não
   uma degradação proporcional.
3. Onde o run cai nessa faixa **varia entre execuções idênticas**, por fator 4 (208 mil a
   857 mil). O sistema tem comportamento biestável, não uma vazão característica.

**Consequência metodológica — é a lição central desta série:** nenhuma comparação entre as
duas arquiteturas baseada em **um run por configuração** se sustenta. Qualquer diferença
menor que 4× estaria dentro da dispersão da própria configuração. O artigo precisa relatar
**dispersão de várias repetições**, não um valor único — e essa exigência vale igualmente
para o monolito, que ainda não foi repetido.

**Correção de leitura intermediária:** com rep1 e rep2 apenas (238 mil e 208 mil, alarme
71,5% e 76,1%), a série parecia indicar diferença *sistemática* entre 16/08 e 19/08. A rep3
(495 mil, alarme 44,8%) desfaz essa leitura: é dispersão ampla, não um degrau entre datas.
Duas repetições concordantes não bastaram para concluir; a terceira mudou a conclusão.

**Em aberto — não preencher com suposição:** o que faz o broker cruzar o watermark cedo numa
execução e tarde em outra não está identificado. Diferenças conhecidas em relação ao `00:54`,
nenhuma testada: o `k6-stress.js` mudou (ganhou `timeout: '30s'` e tags por requisição) e as
JVMs partiram frias (~1,5 min de `healthy` antes da carga). Ver `BACKLOG.md` 0-ZERO-E.

---

## A8. O equilíbrio do distribuído é frágil por construção: consumo ≈ publicação, sem folga

No único run que não travou (`00:54`), as taxas medidas foram:

| | |
|---|---|
| publicação | **901/s** |
| consumo | **901/s** |
| déficit | **−1/s** |
| fila `ready` máx | 1.247 |
| memória do broker no fim | 177,8 MiB, **abaixo** do watermark (224,1) e caindo |

O sistema encontrou equilíbrio — mas **com folga zero**. Consumo igual a publicação significa
que qualquer perturbação que reduza o consumo, ou aumente a publicação, faz a fila crescer;
e fila crescendo é memória subindo em direção ao watermark, que é o gatilho de A6.

Nos runs que travaram, o consumo caiu para 341–584/s enquanto a publicação continuava acima —
e aí a realimentação de A6 assume.

**A condição de estabilidade** que o sistema deveria satisfazer é
`consumo ≥ publicação + margem`. Ele satisfaz `consumo ≈ publicação`, sem margem. Não há
amortecedor: a fila só absorve rajada se houver memória sobrando no broker, e não há — o piso
ocioso da BEAM é 172,7 MiB num container de 333 MiB (ver A2).

**Por que vale para o artigo:** explica por que o distribuído não degrada suavemente. Um
sistema com margem de consumo absorve excesso na fila e volta ao normal; este opera no ponto
exato de equilíbrio, onde a fila é o único amortecedor e o amortecedor tem pouca memória. Por
isso a resposta é um degrau e não uma curva.

**Evidência:** `fila.csv` e `broker.csv` dos quatro runs uniformes de 16 e 19/08.

---

## A9. O que enche o broker não são as mensagens — é o alocador do Erlang (19/08)

Decomposição da memória medida **durante** um run com o alarme ligado
(`rabbitmq-diagnostics memory_breakdown`):

| item | | fração |
|---|---|---|
| **`reserved_unallocated`** | **119,7 MiB** | **47,35%** |
| `code` | 41,2 MiB | 16,28% |
| `other_system` | 29,7 MiB | 11,73% |
| `other_proc` | 17,4 MiB | 6,91% |
| `connection_channels` | 11,0 MiB | 4,32% |
| `binary` | 10,7 MiB | 4,21% |
| **`queue_procs`** (as mensagens) | **9,9 MiB** | **3,92%** |
| demais | ~11 MiB | ~5% |

**As mensagens ocupam 9,9 MiB — 3,9% do total.** O maior item, com quase metade da memória,
é `reserved_unallocated`: memória que o alocador do Erlang reservou do sistema operacional e
**não está usando para nada**. Ela conta contra o watermark do mesmo jeito.

**Isto reorganiza várias conclusões anteriores:**

1. **Explica a dispersão de A7.** O gatilho do alarme não é o volume de trabalho: é o estado
   do alocador, que depende do padrão de alocação e não é determinístico entre execuções.
   Daí runs de configuração idêntica cruzarem o watermark em 1min31s ou em 14min19s. Medido:

   | run | início da carga → primeiro alarme |
   |---|---|
   | `00:54` 16/08 | **14min19s** |
   | rep1 19/08 | 2min12s |
   | rep3 19/08 | **1min31s** |

2. **Confirma A2 pelo mecanismo, não só pelo resultado.** Mandar mensagens para disco recupera
   no máximo os ~10 MiB de `queue_procs`. O que ocupa o container não é fila.

3. **Enfraquece qualquer ajuste fino de memória** (inclusive a proposta de subir o broker de
   20 em 20 MiB): dar mais memória tende a fazer o alocador reservar mais, sem garantia de
   afastar o alarme na mesma proporção.

4. **A taxa de consumo não é a causa da divergência.** Nos primeiros ~2 min de carga os três
   runs estavam equilibrados, com déficit **zero** (publicação ≈ consumo: 635/634, 690/690,
   564/563). A diferença está inteiramente em **quando a memória cruza o watermark**.

**Confounds descartados por medição nesta sessão** — nenhum explica a divergência com o
`00:54`: limites de memória (configuração byte-idêntica), timeout HTTP (60 s deu o *pior*
resultado, 154.667), governor de CPU (`performance` nos dois), link de rede (1 Gbps nos dois),
temperatura e throttling (61 °C de 100, 3.571 MHz, zero throttling), saturação do gerador
(cliente a 13,7% de CPU, load 0,25 em 14 núcleos), latência de rede (RTT 0,18 ms sob carga),
contenção de banco (`esperando_lock` = 0, 1,8 conexão ativa de 30).

**Evidência:** `rabbitmq-diagnostics memory_breakdown` durante o run
`2026-08-19f--timeout60-r2`; `broker.csv` e `fila.csv` dos runs de 16 e 19/08.

---

## A10. O monolito é previsível; o distribuído não é — a comparação central (19/08)

> **SUPERADO por A16 (mesmo dia).** A dispersão medida aqui era efeito de o watermark do
> broker estar 94 MiB abaixo da demanda real, não propriedade da arquitetura. Corrigido o
> dimensionamento, o distribuído entregou 906.891 transações com dispersão de 0,4% entre
> repetições. Mantido como registro do caminho percorrido — e como exemplo de conclusão
> plausível que mais medição derrubou.

Mesmo orçamento (4,0 CPU / 2500 MiB), mesma carga (1000 rps, 15 min, perfil uniforme), mesmo
gerador, mesmo cabo, mesmo dia. Nove runs.

| sistema | n | média | desvio | **CV** | mín | máx | amplitude |
|---|---|---|---|---|---|---|---|
| **monolito** | 3 | 894.508 | 17.902 | **2,0%** | 874.017 | 907.118 | **3,8%** |
| **distribuído** | 6 | 350.878 | 278.653 | **79,4%** | 151.457 | 856.996 | **465,8%** |

Runs individuais:

| monolito | | distribuído (timeout 30 s) | | distribuído (timeout 60 s) | |
|---|---|---|---|---|---|
| r1 | 902.388 | `00:54` 16/08 | 856.996 | t60-r1 | 154.667 |
| r2 | 907.118 | rep3 | 495.310 | t60-r2 | 151.457 |
| r3 | 874.017 | rep1 | 238.622 | | |
| | | rep2 | 208.216 | | |

**O resultado não é "o monolito é mais rápido" — é "o monolito é previsível".** Um coeficiente
de variação de 2,0% contra 79,4% separa um sistema cujo comportamento se pode prometer de um
que entrega entre 151 mil e 857 mil dependendo de como o alocador do Erlang se comportou
naquela execução.

**Carga absorvida** (`dropped_iterations`, de 900.000 nominais):

| | descartadas |
|---|---|
| monolito | **383 a 2.746** |
| distribuído | **40.709 a 470.535** |

O monolito absorve a carga oferecida; o distribuído devolve até metade sem processar.

**Latência:** mediana do monolito em 8,9 / 8,9 / 9,7 ms nos três runs. No distribuído variou
de 5,4 ms a 7.245 ms — três ordens de grandeza entre execuções da mesma configuração.

**Como cada um consome o orçamento:** o monolito usa o que tem — app a 139,5% de CPU (de
200% disponíveis), postgres com até 102 conexões ativas. O ledger do distribuído ficava a
15,9% de CPU com o banco em 1,8 conexão ativa: parado, esperando o broker (ver A6).

**Integridade:** `sum(balance)` exato nos nove runs, zero restart, zero OOM, zero deadlock,
`esperando_lock` máximo de 1 no monolito. O T-05 sustentou 907 mil transações sem desvio.

**A causa da dispersão do distribuído está diagnosticada, não suposta:** A6 (consumir exige
publicar — o consumo para quando o alarme bloqueia a publicação) e A9 (47% da memória do
broker é reserva ociosa do alocador; as mensagens são 3,9%). O gatilho é estado de alocador,
que não é determinístico entre execuções.

**Ressalva de honestidade:** três runs do monolito e seis do distribuído são pouco para
estatística formal. O que sustenta a conclusão não é o n, é a **separação**: 3,8% contra
465,8% de amplitude não se explica por tamanho de amostra. E a diferença tem mecanismo
identificado, o que a distingue de coincidência.

**Nota sobre o `timeout` de 60 s:** os dois runs a 60 s ficaram em 154.667 e 151.457 (CV de
1,5%) e alarmaram em **35 s exatos** nos dois, contra 1min31s a 2min12s nos de 30 s. Timeout
mais longo do cliente piorou o servidor de forma sistemática — o cliente que desconecta antes
libera recursos que o gateway segurava. Reforça `0-ZERO-H`: recusar rápido ajuda o servidor,
não só o cliente.

---

## A11. O distribuído não era limitado por capacidade — era limitado pelo próprio flow control (19/08)

**Run de diagnóstico**, com o flow control efetivamente removido (watermark 235MB → 370MB) e
+50 MiB ao broker (333 → 383 MiB), tirados do ledger (−30) e do notification (−20). Orçamento
total intacto em 2500 MiB. Tudo o mais idêntico: mesma carga, mesmo gerador, mesmo coletor,
mesmo dia.

| | série de hoje (5 runs) | **diagnóstico** | monolito (3 runs) |
|---|---|---|---|
| transações | 151.457 – 495.310 | **822.047** | 874.017 – 907.118 |
| `dropped_iterations` | 212.938 – 470.535 | **1.027** | 383 – 2.746 |
| **FALHA REAL** | 112.844 – 192.482 | **39** | 130 – 32.880 |
| mediana | 5.830 – 7.245 ms | **5,7 ms** | 8,9 – 9,7 ms |
| p95 | 30.000 ms (teto) | **131,5 ms** | 115,4 – 1.659 ms |
| alarme do broker ON | 44,8% – 80,6% | **0,0%** (nunca disparou) | — |
| conexões bloqueadas | 38% – 59% das amostras | **0 de 199** | — |
| publish / deliver | 288/231 – 592/584 | **912 / 868** | — |

**A categoria de espera indeterminada praticamente desapareceu: 39 requisições, contra 112 mil
a 192 mil.** O que restou de recusa foram 84.427 respostas 503 imediatas
(`x-max-length` + `reject-publish`) — resposta *determinada*, que o cliente pode reenviar com
a mesma chave de idempotência.

### O broker NÃO saiu de controle

Pico de **318,4 MiB** num container de 383 — 83% do limite, estabilizado, sem OOM-kill e sem
restart. `sum(balance)` exato.

Isto é o número mais importante do achado: **a demanda real de memória do broker sob 1000 rps
é ~318 MiB, e o watermark estava em 224,1 MiB — 94 MiB ABAIXO da demanda.** O flow control não
estava protegendo contra um vazamento; estava disparando porque o limiar fora posto abaixo do
que a operação normal exige. E, uma vez disparado, o defeito de acoplamento (A6) transformava
o bloqueio em parada auto-sustentada.

### O que isto muda nas conclusões do dia

1. **A arquitetura assíncrona não é intrinsecamente mais lenta neste banco de ensaio.** Com o
   flow control fora do caminho, o distribuído entregou 822.047 contra a média de 894.508 do
   monolito — **8% abaixo**, com mediana melhor (5,7 ms contra 8,9 ms) e p95 comparável. Antes
   deste run a diferença aparentava ser de 2× a 6×.
2. **A dispersão de fator 4 (A7) tem causa identificada:** o sistema operava com o limiar de
   proteção abaixo da demanda, então *qualquer* variação no estado do alocador (A9) decidia se
   o run cruzava o limiar em 35 s ou em 14 min. Removido o limiar mal posto, a dispersão
   deixa de ter por onde agir.
3. **Enfraquece a hipótese de reboot/horário.** Este run foi depois do reboot, às 15h45, e
   entregou 822 mil. A correlação com o período do dia não se sustenta como explicação.
4. **A10 precisa ser lido com esta ressalva.** A comparação monolito × distribuído da série de
   hoje mediu um distribuído com o watermark mal dimensionado. A diferença de *previsibilidade*
   continua real e vale reportar — mas a de *vazão* era, em boa parte, artefato de
   configuração.

### O que NÃO está resolvido

- O defeito de A6 continua no código. Este run apenas evitou o gatilho; o acoplamento
  (consumir exige publicar) segue lá e voltaria a travar se o alarme disparasse.
- Sem flow control, a proteção contra crescimento descontrolado do broker sai junto. O
  desenho correto não é "remover o alarme", é **posicionar o watermark acima da demanda
  medida** (~318 MiB) e abaixo do limite do cgroup, o que exige o container maior.
- ~~Um run só.~~ **CONFIRMADO em repetição** (19/08, 16h45):

| | diag r1 | diag r2 |
|---|---|---|
| transações | 822.047 | **825.303** |
| iterações | 906.474 | 905.857 |
| `dropped_iterations` | 1.027 | 1.644 |
| mediana | 5,7 ms | 6,0 ms |
| p95 | 131,5 ms | 146,4 ms |
| alarme ON | 0 de 199 | **0 de 197** |
| pico do broker | 318,4 MiB | 308,8 MiB (limite 383) |
| publish / deliver | 912 / 868 | 913 / 874 |

**0,4% de diferença entre os dois.** O distribuído bem dimensionado é *tão* reprodutível
quanto o monolito — a dispersão de fator 4 era inteiramente efeito do limiar mal posto.

**Evidência:** `runs/2026-08-19j--DIAG-sem-flowcontrol-dist-servidor/` e o par `-cliente`.

---

## A12. Memória anônima × cache: o critério certo para dimensionar (19/08)

Medição do cgroup v2 (`memory.stat`) **no pico** do run, separando o que é memória real
(`anon`, não reclamável) do que é cache de arquivo (`file`, o kernel descarta sob pressão):

| serviço | limite | **anon** | file | folga real | anon% |
|---|---|---|---|---|---|
| **gateway** | 805M | **789M** | **0M** | **16M** | **98,0%** |
| ledger | 602M | 570M | 0M | 32M | 94,8% |
| notification | 385M | 361M | 0M | 24M | 93,8% |
| rabbitmq | 383M | 204M | 47M | 179M | 53,1% |
| **postgres** | 250M | **24M** | **205M** | 226M | **9,4%** |
| redis | 75M | 48M | 0M | 27M | 63,9% |

**Os três JVMs têm `file = 0`.** Toda a memória deles é anônima: se pedirem mais e não houver,
o kernel **mata o container** — não existe cache para descartar antes. O gateway opera a
**16 MiB do OOM-kill**.

**O postgres é o oposto:** 24 MiB de memória real e 205 MiB de cache. Ele *parecia* cheio
(230 de 250 no `docker stats`) mas 89% é reclamável. Era o candidato errado a receber margem —
e foi exatamente o que a regra de volatilidade fez em `331fd5c`, dando-lhe 2σ ≈ 72 MiB.

**Sobre reduzir o heap das JVMs — a medição desaconselha:**

| serviço | `-Xmx` | anon | **não-heap** |
|---|---|---|---|
| gateway | 519m | 789M | **270M** |
| ledger | 360m | 570M | **210M** |
| notification | **128m** | 361M | **233M** |

O não-heap domina. No notification são 233 MiB de não-heap contra 128m de heap — quase o
dobro. Metaspace, code cache, pilhas de thread e buffers diretos crescem com a **concorrência**,
não com o heap; com virtual threads e AMQP isso é o grosso do consumo. Cortar `-Xmx` libera
pouco e piora o GC. Confirma, com mecanismo, por que a regra de dimensionar por heap falhou.

**Paginação do RabbitMQ — medida diretamente, não está acontecendo:**

```
fila                          messages  messages_ram  messages_persistent
hydra.payment.commands             498           498                  498
```

`messages` = `messages_ram`: nada foi para disco. E `messages_persistent` = 498 mostra que as
mensagens **já são duráveis** — já estão gravadas; o que fica na RAM é uma cópia, e paginar só
descartaria essa cópia. Fecha o argumento de A2 e A9: não há volume de mensagem para mover.

**Proposta de rebalanceamento por medição** (não aplicada, requer aprovação):

| serviço | hoje | proposto | razão |
|---|---|---|---|
| gateway | 805 | **855** | 16 MiB de folga não reclamável é risco de OOM |
| ledger | 602 | **632** | idem, 32 MiB |
| notification | 385 | **405** | idem, 24 MiB |
| postgres | 250 | **160** | 89% do uso é cache reclamável |
| redis | 75 | **65** | 48 MiB anon de 75 |
| rabbitmq | 383 | **383** | pico de 318 MiB, margem adequada |

Soma: 2500 MiB, inalterada. **Risco a testar:** cortar 90 MiB do postgres reduz o cache de
página e pode aumentar I/O de disco — precisa de run comparativo, não de suposição.

---

## A13. O outbox é luxo NESTE sistema — e o motivo é uma limitação a declarar (19/08)

Pergunta dos autores: implementar o outbox (0-ZERO-D) é necessário ou luxo?

**A resposta veio de ler o que o serviço de notificação faz.** `NotificationListener.handle()`
tem um corpo só:

```java
logger.info("Notification dispatched for transaction {} with status {}",
        notification.transactionId(), notification.status());
```

E o `application.yml` fixa `root: WARN`, sem nenhum nível para `io.hydra`. **Portanto o
`logger.info` não emite nada.** O serviço de notificação consome a mensagem e não produz
efeito observável algum.

### Consequência para a decisão do outbox

O argumento que justificava o outbox era garantir a **saída** do processamento — num motor de
pagamentos, perder a notificação seria tão grave quanto perder a transação. Esse argumento
**não se aplica ao sistema medido**: perder uma notificação que só chamaria um log desligado
não custa nada mensurável.

Sobra o outro motivo: a publicação é o que **bloqueia** a thread do listener e produz a parada
de A6. Mas A11 mostrou que, com o watermark dimensionado acima da demanda medida, o alarme
não dispara e a parada não ocorre — dois runs, zero amostras com alarme.

**Conclusão: para o TCC, o outbox é luxo.** O defeito de A6 é um **resultado a reportar**, não
um obstáculo a remover, e a correção de menor custo para o gatilho já foi demonstrada
(dimensionar o watermark). Implementar tabela de outbox, publicador e mudança transacional
teria custo real de implementação e apagaria o achado.

**Continua verdadeiro que o outbox é a correção certa em um sistema real**, onde a notificação
tem consumidor de verdade. O que muda é a prioridade: aqui ela é zero.

### A limitação que isto expõe — declarar na metodologia

O serviço de notificação é um **stub** e consome **405 MiB do orçamento de 2500** (16%) para
não fazer nada. Duas consequências para a comparação:

1. **O custo do distribuído está SUBESTIMADO.** Um consumidor real (gravar, chamar API,
   enviar push) competiria por CPU, memória e banco. A arquitetura assíncrona aparece aqui em
   sua forma mais barata possível.
2. **O orçamento do distribuído está pior aproveitado do que o número sugere.** O monolito usa
   os 2500 MiB inteiros para trabalho útil; o distribuído gasta 16% num processo que apenas
   descarta mensagens. Isso é inerente a ter um serviço a mais, mas a magnitude é artefato do
   stub, não da arquitetura.

Nenhuma das duas invalida a comparação — mas as duas precisam estar escritas, porque puxam o
resultado em direções opostas e um leitor atento vai perguntar.

---

## A14. Como dimensionar memória de container: a regra que sobreviveu a três tentativas erradas

Este projeto errou o dimensionamento de memória três vezes, cada uma por um critério
plausível e insuficiente. O que restou é uma regra que **depende do tipo de processo**.

### As três tentativas erradas

**1. Por heap da JVM** (dimensionar o container como `-Xmx` + folga fixa). Falhou porque o
não-heap domina:

| serviço | `-Xmx` | anon medido | **não-heap** |
|---|---|---|---|
| gateway | 519m | 789M | **270M** |
| ledger | 360m | 570M | **210M** |
| notification | **128m** | 361M | **233M** |

No notification o não-heap é quase o dobro do heap. Metaspace, code cache, pilhas de thread e
buffers diretos crescem com a **concorrência**, não com o heap — com virtual threads e AMQP,
são eles o grosso do consumo. Reduzir `-Xmx` libera pouco e piora o GC.

**2. Por volatilidade em cruzeiro** (commit `331fd5c`: dar 2σ de margem a quem varia mais).
Deu margem ao postgres, cuja variação é pico de checkpoint absorvido sem prejuízo, e tirou do
broker, cuja folga é estrutural — é ela que separa flow control de OOM-kill. Custou vazão.
Ver A2.

**3. Por `anon` × `file`** (tratar memória de arquivo como cache descartável e cortá-la).
Aplicado em 19/08: postgres 250 → 160 MiB, porque 205 dos 230 MiB apareciam como `file`.
Resultado: **−11,7% de vazão** (825.303 → 728.676) e `backlog_full` mais que dobrando
(80.553 → 177.833), com o alarme do broker **nunca** disparando — a causa não era a fila.

A decomposição detalhada explica:

```
postgres, limite 160 MiB          shared_buffers configurado = 128 MiB
  file        126,5 MiB
  shmem       121,4 MiB   <- e o shared_buffers, NAO e cache descartavel
  anon         12,8 MiB
```

**Quase todo o `file` do postgres é `shmem`** — memória compartilhada, o *working set* do
banco. Cortar o container para 160 MiB deixou espaço só para o `shared_buffers` e **zerou o
cache de página do SO**, empurrando leituras para o disco. A taxa de acerto ficou em 99,34% —
que parece ótima, e é a armadilha: os 0,66% restantes viraram I/O real no caminho crítico, e
o consumo do ledger caiu de 874/s para 766/s.

### A regra que funciona

> **limite = `anon` + `shmem` + margem**
>
> onde a margem cobre (a) a variação medida e (b) o cache de página que o processo
> efetivamente usa.

Ela se comporta diferente conforme o processo:

- **JVM**: `shmem` ≈ 0, `file` ≈ 0. Toda a memória é anônima e **não reclamável** — se faltar,
  o kernel mata, sem cache para descartar antes. O limite tem de cobrir `anon` no pico com
  margem folgada.
- **Banco de dados**: `shmem` é o `shared_buffers` (intocável) e o `file` restante é cache que
  **evita I/O**. Cortar não causa OOM, causa lentidão — mais insidioso, porque não aparece
  como falha, só como vazão menor.
- **RabbitMQ/BEAM**: o cgroup mede **acima** da contabilidade interna do broker (331,4 contra
  318,4 MiB). O limite tem de ser dimensionado pelo cgroup, e o watermark, pela contabilidade
  interna — são números diferentes e ambos importam.

### Demanda real medida deste sistema (1000 rps, perfil uniforme)

| serviço | demanda (pico cgroup) |
|---|---|
| gateway | **825 MiB** (com 805 de limite ficava colado no teto: 805,0 e 804,8) |
| ledger | 574 |
| notification | 367 |
| rabbitmq | 331 |
| postgres | 234 |
| redis | 75 (preenche o que se der: `maxmemory` 50mb + overhead > container) |
| **soma** | **2.406 de 2.500** |

Sobram **94 MiB** para margem em todo o sistema. **O distribuído consome praticamente todo o
orçamento apenas para existir** — enquanto o monolito entrega 894 mil transações com dois
containers e sobra de cache no banco. Isso é resultado, não detalhe de configuração.

---

## A15. A idempotência do distribuído degrada em silêncio sob carga (19/08)

Medido no redis ao fim de um run de 15 min a 1000 rps:

| | |
|---|---|
| `used_memory_peak` | **50,03 MB** (`maxmemory` = 50mb — bateu no teto) |
| **`evicted_keys`** | **784.805** |
| `expired_keys` | 121.704 |
| TTL configurado | **PT10M** (10 minutos) |

A ~900 req/s, dez minutos de TTL significam ~540 mil chaves vivas. Em 50 MB não cabem, e a
política `allkeys-lru` despeja **muito antes do TTL vencer**. **A janela real de idempotência
não é de 10 minutos — é de poucos segundos.**

**Por que isso não apareceu como falha:** no perfil uniforme cada requisição usa uma chave
nova (`crypto.randomUUID()`) e não há reenvio, então nenhuma consulta depende de a chave ainda
existir. O defeito é invisível exatamente no perfil que foi usado em todos os runs.

**Onde apareceria:** no perfil realista, com reenvio da mesma chave. Uma chave despejada faz o
reenvio ser tratado como pagamento novo — **cobrança em duplicidade**.

**Assimetria com o monolito, e ela é real:** o monolito resolve idempotência por `unique
constraint` em `idempotency_key`, no banco. Ele **nunca despeja**. Sob pressão de memória a
garantia do distribuído degrada silenciosamente; a do monolito não degrada.

Nota: T-04 **está** aplicado — `putIfAbsent` usa `setIfAbsent` (verificado em
`RedisIdempotencyCache`). O problema não é a atomicidade da reivindicação, é a **retenção**.

**Alavanca:** o limite efetivo é o `maxmemory 50mb` do próprio redis, não o container de
75 MiB. Aumentar o container sem mexer no `maxmemory` não muda nada — e não há 490 MB
sobrando no orçamento para conter 540 mil chaves. Reduzir o TTL tornaria a janela **declarada**
compatível com a real, o que é mais honesto que prometer 10 minutos e entregar segundos.

---

## A16. A fragilidade é o achado, não a vazão — 4,4× por distribuição de memória (19/08)

**Bem dimensionado, o distribuído iguala e supera o monolito.** A tese que a série do dia
sugeria — "o assíncrono entrega menos e é imprevisível" — **não se sustenta**.

| | dist final | monolito (3 runs) |
|---|---|---|
| transações | **906.891** | 874.017 – 907.118 |
| `dropped_iterations` | **596** | 383 – 2.746 |
| FALHA REAL | **590** | 130 – 32.880 |
| `backlog_full` | **0** | — |
| mediana | **5,3 ms** | 8,9 – 9,7 ms |
| p90 | **36,4 ms** | 25,6 – 164,3 ms |
| p95 | **62,0 ms** | 115,4 – 1.659 ms |
| `sum(balance)` | exato | exato |

906.891 contra os 907.118 do melhor run do monolito: **227 transações de diferença**, com
latência melhor em toda a distribuição. `publish` 974/s = `deliver` 975/s — equilíbrio exato,
fila nunca cheia, zero recusa.

### A trajetória — mesmo código, mesmo orçamento de 2500 MiB, mesma carga

| configuração | transações |
|---|---|
| início do dia (rabbitmq 300M, watermark 235MB) | **208.216** |
| revertida aos limites de 16/08 (rabbitmq 333M) | 238.622 |
| sem flow control (diagnóstico, rabbitmq 383M) | 825.303 |
| rebalanceada com erro (postgres 160M) | 728.676 |
| **final** (855/585/385/350/250/75, watermark 340MB) | **906.891** |

**Fator 4,4 de diferença, e nenhuma linha de código mudou entre a primeira linha e a última.**

### Por que o distribuído é frágil: a soma não fecha

Demanda medida no pico contra o orçamento:

| serviço | demanda | limite final | folga |
|---|---|---|---|
| gateway | 824,1 | 855 | 30,9 |
| ledger | 574,8 | 585 | **10,2** |
| notification | 367,2 | 385 | 17,8 |
| rabbitmq | 286,0 | 350 | 64,0 |
| postgres | 232,3 | 250 | 17,7 |
| redis | 74,7 | 75 | **0,3** |
| **soma** | **2.359,1** | **2.500** | **140,9** |

**Seis processos disputando 2.500 MiB deixam ~141 MiB de folga total** — e ela não é
transferível livremente, porque cada um tem um piso próprio. Dois containers operam com menos
de 11 MiB de margem.

O monolito faz o mesmo trabalho com **dois** processos: postgres 1400M e app 1100M, com o
banco sobrando cache. Ele não tem como ser desbalanceado — não há entre quem distribuir.

### O mecanismo da fragilidade: erro pequeno, efeito não linear

Três erros de dimensionamento, todos pequenos em valor absoluto, todos caros:

| erro | magnitude | custo medido |
|---|---|---|
| 33 MiB a menos no broker (`331fd5c`) | 1,3% do orçamento | vazão para 208 mil (**−77%**) |
| 90 MiB a menos no postgres | 3,6% do orçamento | **−11,7%** de vazão, `backlog_full` 2,2× |
| watermark 94 MiB abaixo da demanda | — | alarme em 35 s em vez de 14 min |

O efeito não é proporcional porque atravessa um **limiar**. Memória insuficiente no broker →
alarme → flow control bloqueia publicação → o consumidor, que também publica (A6), para →
a fila não drena → o alarme não desliga. Um erro de 1,3% no orçamento aciona uma
realimentação que derruba 77% da vazão.

**O monolito não tem esse limiar.** Ele degrada continuamente: mais carga, mais latência,
eventualmente recusa. A resposta é sempre proporcional à causa.

### O que declarar no artigo

1. **Não é "o monolito é melhor".** Em vazão e latência, o distribuído bem configurado ganha.
2. **É "o distribuído tem uma superfície de configuração muito maior, e o custo de errar nela
   é não linear".** Seis limites de memória, um watermark, `prefetch`, `x-max-length`,
   `maxmemory` do redis, TTL de idempotência — cada um com faixa estreita de acerto. O
   monolito tem dois limites e nenhuma fila.
3. **Os defeitos latentes só aparecem quando algo sai do lugar** e desaparecem quando tudo
   está ajustado — o que os torna mais perigosos, não menos: A6 (consumir exige publicar) e
   A15 (idempotência despejando 784 mil chaves). Nenhum apareceu no run final; ambos continuam
   no código.
4. **O ajuste que produziu 906.891 foi encontrado em um dia de trabalho experimental, com
   instrumentação dedicada.** Sem medir `anon` × `shmem` por container e a contabilidade
   interna do broker contra o cgroup, não havia como chegar lá por raciocínio.

### Correção a A10

A10 concluiu "o monolito é previsível, o distribuído não é" a partir de CV 2,0% contra 79,4%.
**Aquela dispersão era artefato de configuração**, não propriedade da arquitetura: os dois
runs de diagnóstico ficaram a 0,4% um do outro, e o final entregou 906.891. O que A10 mediu
foi um distribuído com o watermark 94 MiB abaixo da demanda. A conclusão correta é a deste
achado — fragilidade de configuração, não imprevisibilidade intrínseca.

---

## A17. Trabalho de banco por transação — a investigar (20/08)

Medido em `pg_stat_user_tables` durante um run do distribuído (709.046 transações no momento
da amostra):

| tabela | seq_scan | idx_scan | n_tup_ins | n_tup_upd | por transação |
|---|---|---|---|---|---|
| accounts | 1 | **5.822.800** | 50.000 | 1.418.100 | **8,2 buscas** + 2 updates |
| transactions | 2 | **2.836.400** | 709.046 | 0 | **4,0 buscas** + 1 insert |
| ledger_entries | 2 | 1.418.200 | 1.418.200 | 0 | 2,0 buscas + 2 inserts |
| idempotency_keys | 3 | 0 | **0** | 0 | — (não usada, ver A18) |

**Zero varredura sequencial** — os índices existem e estão sendo usados
(`accounts_pkey`, `transactions_pkey`, `idx_transactions_idempotency_key`,
`idx_ledger_entries_transaction`, e os de `idempotency_keys`).

**A investigar:** são ~12 buscas de índice e 5 escritas por transação. Os updates e inserts
batem com o esperado (2 contas movidas, 2 partidas dobradas, 1 transação). Mas **8,2 buscas em
`accounts` por transação** é bem mais que as 2 do duplo `SELECT ... FOR UPDATE`, e **4,0 em
`transactions`** é mais que o necessário para inserir uma linha. De onde vêm as outras ~6 e ~3
exige leitura do caminho de código — **não investigado, não corrigir por conta própria**.

**Por que importa:** a 1000 tx/s isso é ~12 mil buscas e 5 mil escritas por segundo num único
núcleo. O postgres do distribuído satura CPU (79,9% de média, **99,7% de pico** com 1,0 CPU) e
é hoje o gargalo real do sistema — as duas realocações de CPU de 20/08 confirmaram isso por
eliminação: dar 0,1 ao ledger fez ele **usar menos** CPU (67,0% → 65,2%), porque não estava
limitado por cota, e sim esperando o banco.

**Contraste com o monolito, e ele é contraintuitivo:** o monolito faz **mais** trabalho de
banco — 907.118 inserts **e** 907.118 updates em `idempotency_keys`, numa tabela que chega a
**488 MB**. O distribuído economiza ~1,8 milhão de escritas ao resolver idempotência no redis.
Ainda assim o postgres dele satura, porque recebe **1,0 CPU contra os 2,0 do monolito** — o
orçamento é o mesmo, mas o distribuído tem seis bocas para alimentar em vez de duas.

---

## A18. A idempotência do distribuído está exposta — e o monolito não (20/08)

Continuação de A15, agora com a cadeia inteira verificada. **Ambos os projetos declaram a
mesma tabela no schema:**

```sql
create table if not exists idempotency_keys (
    ...
    idempotency_key varchar(80) not null unique,
```

**Mas só o monolito a usa.** Estado ao fim de um run de 15 min a 1000 rps:

| | monolito | distribuído |
|---|---|---|
| linhas em `idempotency_keys` | **907.118** | **0** |
| `UNIQUE` em `transactions.idempotency_key` | — | **não existe** (só `transactions_pkey` e as duas FKs) |
| mecanismo efetivo | `unique constraint` no banco | **exclusivamente o redis** |
| chaves despejadas no run | — | **784.805** |
| TTL declarado | permanente (linha no banco) | PT10M, **real de segundos** |

**A cadeia de exposição:**

1. a idempotência do distribuído vive **só** no redis;
2. o redis, com `maxmemory 50mb` e `allkeys-lru`, despeja **784.805 chaves** por run;
3. a tabela `idempotency_keys`, que serviria de rede de segurança, fica **vazia**;
4. `transactions` **não tem `UNIQUE`** em `idempotency_key` para barrar a duplicata na última
   instância.

**Um reenvio que chegue após o despejo é processado como pagamento novo, silenciosamente.**

**Por que nenhum run mostrou isso:** conferido, houve **zero duplicatas** em todos os runs. Mas
o perfil uniforme gera `crypto.randomUUID()` a cada requisição e **nunca reenvia** — o defeito
não foi exercitado, não é que esteja ausente. O perfil realista reenvia com a mesma chave e
exerceria exatamente este caminho; rodou uma vez em 19/08 e as métricas do cliente
(`outcome_replay`, `outcome_conflito`) se perderam com o painel web.

**Consequência para o artigo:** não é diferença de desempenho, é **diferença de garantia sob
pressão de memória**. O monolito não degrada — a linha no banco não é despejada. O distribuído
troca durabilidade por velocidade num ponto que não está declarado em lugar nenhum do código,
e a troca só aparece quando há reenvio *e* memória apertada ao mesmo tempo.

**Nota:** T-04 está corretamente aplicado (`putIfAbsent` usa `setIfAbsent`). O problema não é
a atomicidade da reivindicação — é a **retenção**. São defeitos independentes.

---

## A19. Onde mora o lock, e onde mora a idempotência — o mapa que faltava (20/08)

Verificado no código, porque uma assimetria aqui invalidaria a comparação.

### Todo o locking é do Postgres, nas duas arquiteturas

Não há lock distribuído no redis: nenhum Redisson, nenhum `RLock`, nenhum SETNX usado como
mutex. O único `setIfAbsent` é a reivindicação da chave de idempotência.

**Isso é atomicidade de escrita, não exclusão mútua** — e a distinção importa:

- **Exclusão mútua** tem duração: seguro o recurso, ninguém mexe *enquanto trabalho*, depois
  solto. É o `SELECT ... FOR UPDATE` do T-05, que trava as duas contas até o commit.
- **Atomicidade de escrita** é instantânea: a operação acontece inteira ou não acontece, e
  ninguém observa meio-termo. Resolve a corrida entre dois gateways com a mesma chave no mesmo
  instante — mas **não segura nada**. Um milissegundo depois a chave está lá e qualquer um
  pode lê-la, sobrescrevê-la, ou vê-la despejada.

**Consequência:** o mecanismo de concorrência sobre saldo é idêntico nos dois sistemas
(T-05 no Postgres). A assimetria está só na idempotência.

### O ledger NÃO fala com o redis

O fluxo real é mais curto do que a intuição sugere:

```
gateway  -> redis     (reivindica: setIfAbsent "IN_PROGRESS")
         -> rabbitmq  (publica o comando)
         -> redis     (grava o 202 como resposta final)
         -> 202 ao cliente

ledger   -> rabbitmq  (consome)
         -> postgres  (2x FOR UPDATE, debito, credito, 2 partidas, 1 transacao)
         -> rabbitmq  (publica notificacao)
```

Zero referências a Redis ou `IdempotencyCache` em todo o caminho de mensageria e aplicação.

**Isto agrava A18:** a chave gravada pelo gateway diz **"aceitei"**, não **"liquidei"**. Ela
nunca é atualizada após a liquidação. Se for despejada e o reenvio chegar, o gateway não tem
como saber se aquele pagamento já moveu dinheiro — essa informação está no Postgres, numa
tabela sem `UNIQUE` na chave de idempotência. **Nenhum dos dois lados guarda o vínculo.**

### A dupla escrita existiu e foi removida — o código está lá, comentado

Dentro de `IdempotencyManager.java` há uma versão anterior, comentada, que consultava o redis
e, no **cache miss**, caía no `IdempotencyJpaRepository` (a tabela do Postgres). Isso explica:

- a tabela `idempotency_keys` existir no schema do distribuído com `unique` e ficar **vazia**;
- o índice `idx_transactions_idempotency_key` existir sem servir a ninguém.

**Reativá-la é a correção que fecha o buraco de A18** — o redis dá velocidade, o banco dá
durabilidade, e o miss consulta o banco em vez de assumir "nunca vi". O custo é o que o
monolito paga: ~907 mil inserts + 907 mil updates e **488 MB** de tabela por run.

**Não reativar sem decisão dos autores:** muda só um dos sistemas e altera o objeto medido.

### Lock no redis daria velocidade? Não — atrasaria

O lock protege o **saldo**, e o saldo vive no Postgres. Um lock no redis seria um segundo
lock coordenando recurso de que ele não é dono: travar no redis, ir ao banco, escrever, voltar
e destravar — duas viagens de rede a mais por transação, com o lock preso durante a ida ao
banco. Mais lento, e frágil (processo que morre com lock preso bloqueia todos até o TTL).

**Onde o redis realmente ganha velocidade** é evitando a consulta ao banco por requisição —
exatamente o que a dupla escrita reintroduziria. O trade-off é esse, e está quantificado:
velocidade (redis, exposto) contra durabilidade (Postgres, 488 MB e ~1,8 milhão de escritas).

---

## A20. Os picos de CPU do Postgres são autovacuum, não saturação (20/08)

Pergunta dos autores: o Postgres picar em ~100% seria "GC dele operando"?

**O Postgres é escrito em C e não tem coletor de lixo.** Mas tem o análogo: o **autovacuum**,
que recupera espaço de linhas mortas em segundo plano.

Distribuição da CPU na janela de carga (140 amostras, run #16):

| | |
|---|---|
| mediana (**trabalho estável**) | **74,1%** |
| p75 | 82,1% |
| p90 | 89,4% |
| p95 | 94,1% |
| máximo | 103,0% |
| amostras > 90% | **13 de 140 (9,3%)** |

**Os picos são raros e têm assinatura temporal:**

```
+7min27s  96,1%     +11min19s 100,2%     +13min45s  97,4%
+8min27s  93,9%     +12min32s 103,1%     +14min32s 101,6%
```

**Nenhum pico antes de 7 minutos**, e depois eles se adensam — o padrão de tabelas crescendo
até cruzar o limiar de autovacuum. Confirmado em `pg_stat_user_tables`: `transactions` com
**10 execuções de autovacuum**, `ledger_entries` com 9, `accounts` com 2.

**Consequência para o dimensionamento:** o trabalho estável é 74%, não 95%. Dar mais CPU não
elimina os picos (o autovacuum usa o que houver), mas evita que eles disputem com o trabalho
de transação. E confirmou-se por medição que dar mais cota **não** melhorou a vazão — ver A17:
o gargalo é trabalho por transação, não cota.

---

## A21. O A6 é mais grave do que se registrou: o gatilho não precisa ser o broker (20/08)

**Experimento isolado**, uma única variável — a cota de CPU do `notification`:

| | #16 (0,15) | #17 (0,10) | **#18 (0,20)** |
|---|---|---|---|
| transações | 906.734 | 865.422 | 906.590 |
| **FALHA REAL** | **0** | **29.062** | 85 |
| `dropped_iterations` | 768 | **18.427** | 912 |
| mediana | 5,4 ms | 6,5 ms | 5,4 ms |
| p90 | 60,5 ms | 153,5 ms | **52,6 ms** |
| **p95** | 103,8 ms | **2.273,4 ms** | **83,6 ms** |
| alarme do broker | **0 amostras** | **0 amostras** | **0 amostras** |

Cortar 0,05 de CPU do `notification` fez o **p95 do cliente saltar de 104 ms para 2,3 s —
22×**. Devolver recuperou tudo, e o #18 tem a melhor cauda da série.

### Por que isto é surpreendente

O `notification`:

- **não está no caminho da resposta ao cliente** — o gateway devolve 202 antes de qualquer
  notificação existir;
- **não toca no banco** e não tem estado;
- usa **7,8% de CPU** (39% da cota de 0,20) — não chega perto de saturar;
- só chama `logger.info`, suprimido por `root: WARN` (ver A13). **Ele literalmente não faz
  nada observável.**

### O mecanismo, e a correção de um registro anterior

A cadeia é o acoplamento de A6, por outra porta:

1. o consumidor da fila de notificações fica lento;
2. a fila de notificações enche;
3. o `convertAndSend` do ledger — dentro do `handle()` — espera;
4. o ledger para de dar ack na fila de **comandos**;
5. a fila de comandos não drena e o gateway sente.

**O alarme do broker NÃO participou: zero amostras nos três runs.**

**Isto corrige A6/A11.** Estava registrado que a parada só ocorre quando o watermark está mal
dimensionado. **Errado.** O watermark é *um* gatilho, não o único. Basta o consumidor da fila
de notificações atrasar por qualquer motivo — cota de CPU, GC, disco, um consumidor real
fazendo trabalho de verdade.

### Valor para o artigo

É a demonstração mais limpa do custo de acoplamento em arquitetura assíncrona: **um serviço
inerte, fora do caminho crítico, derruba a latência do sistema inteiro em 22× ao perder 0,05
de CPU.** Nenhum alarme disparou, nenhum limite foi excedido, nenhum log foi emitido — e o
p95 foi de 104 ms para 2,3 s.

E reforça a limitação de A13 por outro ângulo: se um `notification` que **não faz nada** já
propaga latência ao ser levemente apertado, um consumidor real (gravar, chamar API, enviar
push) tornaria este caminho muito mais sensível. **O custo do distribuído está subestimado, e
esta é a medição que mostra o quanto.**

---

## A22. O estado do host é variável dominante — hibernação e CPU híbrida (22/08)

Sessão de 22/08: a máquina voltou de **hibernação** (sem reiniciar; mesmo boot de 19/08,
3 dias de uptime). Configuração, commit, perfil e gerador **idênticos** aos runs de 19–20/08.

| sistema | 19–20/08 | **22/08 pós-hibernação** | variação |
|---|---|---|---|
| monolito | 907.118 | **668.871** | **−26,3%** |
| distribuído | 906.590 | **835.779** | **−7,8%** |

**Nenhuma linha de código ou configuração mudou.** A integridade passou nos dois
(`sum(balance)` exato, zero restart, zero OOM).

O dado mais expressivo é a mediana do monolito: **8,9 ms → 1.746,7 ms**. Não é a cauda que
piorou — é a distribuição inteira deslocando, o que se espera quando o processador entrega
menos trabalho por segundo.

### Fator 1: limite de potência, não térmico

Durante o run degradado do monolito:

| | |
|---|---|
| frequência média (12 threads) | **2.529 MHz** (contra 3.571 medidos em 19/08) |
| `package_throttle_count` | **409 eventos** |
| temperatura | **58 °C** (limite: 100 °C) |
| governor / EPP | `performance` / `performance` |
| swap em uso | zero |

Throttling com o chip a 58 °C **não é térmico** — é limite de potência da plataforma. Um
CPU hibrida x86-64 de 12 threads (4 P-cores + 8 E-cores) é chip de notebook de 15 W nominais, e é comum o firmware reaplicar um perfil
conservador ao retomar de hibernação.

**A recuperação foi demonstrada por acidente e é reprodutível:** os autores alternaram o
governor para `powersave` e de volta para `performance` antes do run do distribuído. Efeito
medido: frequência média subiu para ~2.919 MHz, os P-cores voltaram a atingir **4.267 MHz**, e
o throttling de pacote caiu de centenas de eventos para **8** no run inteiro.

### Fator 2: CPU híbrida — a média de MHz é enganosa

O CPU hibrida x86-64 de 12 threads (4 P-cores + 8 E-cores) é híbrido, e o coletor era cego para isso:

| tipo | threads | teto | uso médio sob carga |
|---|---|---|---|
| **P-core** (cpu0–3) | 4 | **4.700 MHz** | 39,2% |
| **E-core** (cpu4–11) | 8 | **3.500 MHz** | **45,1%** |

**~70% do trabalho cai nos E-cores** (`8 × 45,1` contra `4 × 39,2`), e **nenhum dos dois
satura** — o escalonador distribui como se os doze threads fossem equivalentes, em vez de
encher os P-cores primeiro. Um E-core não é um P-core lento: tem microarquitetura diferente e
IPC menor, então a penalidade é maior que a razão 3500/4700.

**Consequência metodológica:** a média de MHz sobre 12 threads é dominada pelos 8 E-cores.
Ela **confunde "queda de clock" com "mudança na distribuição P/E"**. A afirmação
"a frequência caiu de 3.571 para 2.529 MHz" **não pode ser sustentada** como explicação — era
média agregada, e o dado por tipo de núcleo não existia.

### O que foi feito a respeito

`monitor-dist.sh` e `monitor-mono.sh` ganharam o bloco 7, idêntico nos dois, gravando
`hostcpu.csv` a cada 5 s:

```
ts, freq_p_mhz, freq_e_mhz, uso_p_pct, uso_e_pct, temp_c, throttle_pkg, throttle_core
```

Validado **rodando**, não só inspecionando — o teste pegou um erro de índice de campo do
`/proc/stat` que reportava 93–97% de uso onde o real era 34–40%.

### Por que isto é decisivo para o artigo

1. **Nenhuma comparação entre runs de sessões diferentes é válida** sem registrar o estado da
   máquina. Só valem comparações dentro da mesma sessão, próximas no tempo.
2. **Oferece explicação plausível para o `00:54` de 16/08** (856.996), que ficou sem causa
   depois de descartar memória, timeout, governor, link, temperatura, gerador, rede, locks e
   coletor. Estado de energia do host é candidato consistente — **ainda não provado**.
3. **A comparação mono × dist de 22/08 é INVÁLIDA** e não deve ser usada: o monolito rodou
   antes do ciclo de governor (~2.529 MHz, 409 throttles) e o distribuído depois
   (~2.919 MHz, 8 throttles). A diferença de queda (−26,3% contra −7,8%) reflete o hardware,
   não as arquiteturas.
4. **Procedimento obrigatório daqui em diante:** reiniciar a máquina antes de bateria de
   medições, rodar mono e dist na mesma sessão e em sequência, e conferir `hostcpu.csv` antes
   de aceitar qualquer run.

---

## A23. A comparação definitiva — quatro runs, uma sessão, host verificado (22/08)

**Esta é a bateria que o artigo deve citar.** Todas as anteriores careciam de controle do estado
da máquina; esta tem. Máquina reiniciada antes de começar (contadores de throttling zerados),
os quatro runs em sequência sem hibernar, com `hostcpu.csv` registrando frequência por tipo de
núcleo, temperatura e throttling.

### Vazão — empate técnico

| perfil | **monolito** | **distribuído** | diferença |
|---|---|---|---|
| uniforme | **906.390** | 899.481 | −0,76% |
| realista | 906.564 | **906.867** | **+0,03%** |

**No perfil realista o distribuído entregou 303 transações a mais.** Quatro runs entre 899 mil
e 907 mil: amplitude de **0,8%**.

### Latência

| run | dropped | mediana | p90 | p95 |
|---|---|---|---|---|
| mono uniforme | 1.112 | 8,1 ms | **22,8 ms** | 158,1 ms |
| dist uniforme | 589 | 6,4 ms | 124,7 ms | 231,7 ms |
| mono realista | 937 | 9,8 ms | 91,1 ms | 215,8 ms |
| **dist realista** | **634** | **5,9 ms** | 64,5 ms | **101,2 ms** |

O distribuído tem **mediana melhor nos dois perfis** (6,4 e 5,9 ms contra 8,1 e 9,8 ms) e
descarta menos. O monolito tem o melhor p90 num run (22,8 ms no uniforme) mas o pior
comportamento no realista (91,1 ms).

### Integridade — perfeita nos quatro

`sum(balance)` = 5.000.000.000,00 exato, **zero duplicata de `idempotency_key`**, zero restart,
zero OOM, zero deadlock. No distribuído o alarme do broker **não disparou** (0 de 198 amostras).

### O host esteve equivalente — e agora isso é medido, não suposto

| run | P-core médio | P-core máx | E-core médio | temp |
|---|---|---|---|---|
| mono uniforme | 3.464 MHz | 4.401 | 2.884 MHz | 66,8 °C |
| dist uniforme | 3.550 MHz | 4.400 | 2.828 MHz | 68,2 °C |
| mono realista | 3.380 MHz | 4.400 | 2.797 MHz | 65,5 °C |
| dist realista | 3.623 MHz | 4.403 | 2.982 MHz | 71,1 °C |

Amplitude de 7% entre o menor e o maior P-core médio. **O reboot restaurou o estado**: contra a
sessão pós-hibernação, o máximo dos P-cores subiu de 3.200 para ~4.400 MHz e o throttling caiu
de 409 eventos para 44–54.

### O hot wallet não estressou nenhuma das duas

O perfil realista concentra 20% do fluxo em 5 contas (medido: as contas 49996–50000 terminaram
com R$ 459 mil a R$ 464 mil cada). **Nenhum dos dois sistemas perdeu vazão** — o monolito fez
906.564 contra 906.390 no uniforme; o distribuído 906.867 contra 899.481.

O `SELECT ... FOR UPDATE` do T-05 absorveu a concentração sem custo mensurável nos dois.

### O A18 NÃO foi exercitado — e isto é uma limitação do experimento, não uma absolvição

| | mono realista | dist realista |
|---|---|---|
| retentativas | **179** | **329** |
| `outcome_replay` | 0 | 0 |
| duplicatas | 0 | 0 |
| chaves despejadas do redis | — | **680.454** |

**329 reenvios em 906 mil requisições = 0,036%.** A retentativa do perfil só dispara quando a
requisição original **falha**, e como quase nada falhou, quase nada foi reenviado. Nos casos em
que a original falhou, a chave frequentemente nunca chegou a existir — então o reenvio é
legitimamente um pagamento novo, e `replay = 0` é o resultado correto.

Enquanto isso o redis despejou **680.454 chaves**. A exposição de A18 continua intacta; o
experimento simplesmente não a tocou.

**Correção necessária no perfil (0-ZERO-K):** para exercitar idempotência é preciso reenviar
uma fração das requisições **bem-sucedidas**, não só das que falharam. Do jeito atual, o
perfil "realista" muda a distribuição de contas mas não gera reenvio significativo.

### O que esta bateria autoriza a afirmar

1. **Em vazão e integridade, as duas arquiteturas empatam** sob 1000 rps com orçamento de
   4,0 CPU / 2500 MiB. A diferença máxima foi 0,8%.
2. **O distribuído tem latência mediana melhor**; o monolito tem cauda mais previsível em um
   dos perfis.
3. **A diferença real está na fragilidade de configuração** (A16), não no desempenho: a mesma
   configuração distribuída, mal distribuída, entregou 208.216 — 4,4× menos.
4. **Nada disto teria sido comparável sem controlar o estado do host** (A22).

---

## A24. A idempotência do distribuído FALHA sob carga — R$ 4,9 milhões cobrados em duplicidade (22/08)

**Este é o achado mais forte do projeto.** Até 22/08 o defeito de A18 era raciocinado a partir
de contadores do redis; agora está medido em transações e em reais.

### O desenho que finalmente exercitou o caminho

Os perfis anteriores nunca executaram a idempotência (0-ZERO-K): o reenvio só disparava quando
a requisição **falhava**, e nesses casos a chave frequentemente nunca chegou a existir —
0,036% de cobertura, `outcome_replay = 0`.

O perfil ganhou `REPLAY_RATIO` (fração de requisições **aceitas** que é reenviada) e
`REPLAY_AGE` (idade mínima antes do reenvio). O segundo parâmetro é o que decide qual defeito
o teste enxerga, e o valor vem de medição:

> 906.867 chaves criadas = 680.454 despejadas + 226.413 expiradas (soma exata).
> Com ~222 mil chaves vivas em regime e entrada de ~1000/s, **uma chave sobrevive ~222 s**
> antes de o LRU despejá-la.

- `REPLAY_AGE=3` → a chave **sempre** existe. Validado: 917 reenvios, **zero duplicatas**.
  O mecanismo funciona quando a chave está lá.
- `REPLAY_AGE=300` → a chave **provavelmente foi despejada**. É o cenário abaixo.

### O resultado

Distribuído, 1000 rps, 15 min, `REPLAY_RATIO=0.05`, `REPLAY_AGE=300` (idade média medida:
**315,9 s**):

| | |
|---|---|
| transações | 867.632 |
| chaves distintas | 846.085 |
| **DUPLICATAS** | **21.547** |
| transações geradas por elas | **43.094** |
| **valor cobrado a mais** | **R$ 4.909.730,87** |
| reenvios enviados | 24.093 |
| reenvios reconhecidos (`replay`) | 1.275 |
| **taxa de duplicação** | **89,4%** dos reenvios |

Do lado do redis: `evicted_keys` 652.019, `keyspace_misses` 879.110.

### O que torna isto grave — a invariante não detecta

**`sum(balance)` permaneceu exato em R$ 5.000.000.000,00.**

A contabilidade fecha porque cada duplicata é uma transferência **válida** entre contas reais:
o dinheiro saiu da conta certa e entrou na conta certa. Só que **duas vezes, para uma ordem
que o cliente deu uma vez**.

Nenhum alarme disparou. Nenhum gate reprovou. Zero restart, zero OOM, zero deadlock. O gate de
integridade que este projeto usa desde o início — `sum(balance)` exato — **é cego para este
defeito**.

Num motor de pagamentos é o pior formato possível de falha: silenciosa, invisível à
reconciliação global, e detectável só por conta e por chave.

### O par completo — o monolito NÃO duplica (medido, 22/08)

Mesmo perfil, mesma taxa, mesma idade de reenvio, mesma sessão:

| | **monolito** | **distribuído** |
|---|---|---|
| reenvios enviados | **28.509** | 24.093 |
| idade média do reenvio | 302,4 s | 315,9 s |
| transações | 902.433 | 867.632 |
| chaves distintas | **902.433** | 846.085 |
| **DUPLICATAS** | **0** | **21.547** |
| **valor cobrado a mais** | **R$ 0,00** | **R$ 4.909.730,87** |
| linhas em `idempotency_keys` | **902.436** | **0** |
| `sum(balance)` | exato | exato |

**28.509 reenvios no monolito, zero duplicatas.** O mesmo estímulo que duplicou 21.547
pagamentos no distribuído não produziu nenhum aqui.

E o monolito ainda entregou **mais transações** (902.433 contra 867.632, +4%) fazendo
**mais** trabalho de banco — ~1,8 milhão de escritas a mais em `idempotency_keys`.

### Por que o monolito não tem isto

A idempotência dele é `unique constraint` em `idempotency_keys.idempotency_key`, no banco. A
linha **não é despejada** por pressão de memória e **não expira em 5 minutos**. O distribuído
declara a mesma tabela no schema mas a deixa **vazia** — resolve tudo no redis (ver A19).

### A leitura para o artigo

Não é diferença de desempenho — em vazão as duas empatam (A23). É **diferença de garantia**:
mesma carga, mesmo orçamento, mesmo cliente, e um sistema cobra R$ 4,9 milhões em duplicidade
enquanto o outro não cobra nada.

E a causa não é "arquitetura assíncrona é insegura". É uma escolha específica: mover a
idempotência para um cache com política de despejo, sem rede de segurança durável. O código
que fazia a dupla escrita **existe comentado** em `IdempotencyManager.java` (A19).

### Consequência para o método

**O gate de validade precisa incluir contagem de duplicatas.** `sum(balance)` exato não basta —
ficou provado que ele passa com 21.547 pagamentos duplicados.

---

## A25. O custo do fallback isolado, e o gargalo real: admissao, nao recurso (23/08)

### O experimento de isolamento

Configuracao restaurada byte-identica ao commit `ac41c4a` -- a que produziu 867.632
transacoes -- com `UNIQUE` removido e `fallback-db=false`. Uma variavel.

| | 867 mil (22/08) | rollback sem fallback | com fallback |
|---|---|---|---|
| transacoes | 867.632 | **789.249** | 656.844 |
| **duplicatas** | 21.547 | **21.315** | **0** |
| `backlog_full` | 10.495 | **78.989** | 62.341 |
| FALHA REAL | 24.472 | 16.636 | 73.303 |

**Decomposicao:**

| trecho | efeito |
|---|---|
| 867.632 -> 789.249 | **-9%**, NAO atribuivel ao fallback (causa nao isolada) |
| 789.249 -> 656.844 | **-17%**, atribuivel ao fallback |

O custo do fallback e **~17%**, nao os 24% que vinham sendo atribuidos a ele. Os outros 9%
tem causa desconhecida -- configuracao identica, mesma maquina, mesmo boot. Candidatos:
as duas instrumentacoes novas (`hostcpu.csv` e `app.csv`, que rodam `docker exec`
periodicos) ou deriva de estado do host (A22). **Nao investigado.**

### O gargalo NAO e recurso -- e admissao

As metricas de aplicacao (novas, via actuator) responderam uma pergunta que estava aberta
desde o inicio do projeto:

| | |
|---|---|
| `pool_esperando` (gateway) | **media 0,0 / max 0** |
| `pool_esperando` (ledger) | media 0,0 / max 1 |
| tempo medio DENTRO do gateway | **245 ms** |
| `http_ativas` (concorrencia interna) | **media 178 / max 1.500** |

**O pool de 30 conexoes nunca teve fila.** O `connection-timeout` de 5s nunca foi acionado.
Hipotese descartada.

**O gateway processa em 245 ms enquanto o k6 mede p95 na casa dos segundos.** A diferenca e
tempo esperando para ser atendido, nao sendo atendido. Com 1.500 requisicoes simultaneas
dentro do processo, elas entram, se acumulam e ficam.

**Isto nao e defeito novo nem foi causado por nenhuma mudanca desta sessao.** E consequencia
estrutural de duas coisas que sempre estiveram la:

1. **Virtual threads sem limite de admissao** -- nao ha pool de threads que barre entrada. O
   gateway aceita tudo o que chega.
2. **Modelo aberto de carga** (`constant-arrival-rate`) -- o k6 envia 1000/s
   independentemente de o servidor acompanhar. Pela Lei de Little, `L = lambda x W`: a
   1000/s com servico de 245 ms, a concorrencia natural e ~245 requisicoes; picos de 1.500
   significam latencia instantanea de ~1,5 s.

**O que mudou foi a instrumentacao, nao o sistema.** Antes de 23/08 nao havia como separar
"tempo de servico" de "tempo de espera" -- so existiam a latencia do k6 (que soma tudo) e o
`docker stats` (que mede recurso, nao tempo).

### Consequencia -- e ela invalida horas de trabalho desta sessao

Varios runs foram gastos remanejando CPU e memoria entre servicos para melhorar latencia.
A medicao mostra que **o gargalo nao era capacidade de processar**: o pool nunca esperou, o
servico leva 245 ms, e a espera esta na fila de admissao.

A correcao certa e o **backpressure do gateway** (`0-ZERO-H`), registrado no backlog desde
19/08 e nunca implementado -- limitar requisicoes em voo e devolver 503 imediato acima do
limite, em vez de aceitar e enfileirar. Converter espera indeterminada em recusa determinada.

### Nota sobre o host

Governor e EPP em `performance`, turbo ligado, `max_perf_pct=100`, RAPL em 45/55/114 W --
**tudo no maximo por configuracao**.

**Correcao de leitura:** o contador `throttle_pkg` e ACUMULADO desde o boot e nao zera em
hibernacao. Compara-lo com os "44-54" dos runs de 22/08 seria erro -- aqueles eram
cumulativos logo apos um reboot, entao coincidiam com o delta do run. O numero valido e o
**delta dentro da janela de carga**, que o `hostcpu.csv` permite calcular. Todo run futuro
deve reportar o delta, nunca o absoluto.

---

## A26. Hibernacao degrada o boost da CPU, e o SO nao consegue forcar de volta (23/08)

Segunda confirmacao de A22, agora com o mecanismo isolado e com instrumentacao que mostra a
cadeia causal inteira.

### O run

Maquina retomada de hibernacao (sem reboot). Configuracao identica ao run anterior, host
verificado no maximo ANTES de rodar.

| | run anterior | **pos-hibernacao** |
|---|---|---|
| transacoes | 656.844 | **426.018** |
| duplicatas | 0 | **0** |
| FALHA REAL | 73.303 | 84.081 |

**-35% de vazao.** Integridade intacta.

### Nao e throttling -- e ausencia de boost

| | run anterior | este |
|---|---|---|
| P-core medio | 3.493 MHz | **2.678 MHz** (-23%) |
| P-core maximo | 4.401 MHz | 4.100 MHz |
| **throttle no run (delta)** | 53 | **0** |

Zero eventos de throttling. O processador nao esta sendo freado por limite de potencia; ele
simplesmente **nao sobe**.

### O SO ja pede o maximo -- a limitacao esta abaixo dele

Conferido com a maquina degradada:

| | |
|---|---|
| `scaling_governor` | `performance` (12 nucleos) |
| `energy_performance_preference` | `performance` (12 nucleos) |
| `intel_pstate/min_perf_pct` | **100** |
| `intel_pstate/max_perf_pct` | **100** |
| `intel_pstate/no_turbo` | **0** (turbo ligado) |
| `intel_pstate/status` | `active` (HWP) |
| `scaling_max_freq` | 4.700.000 kHz |
| `platform_profile` | `performance` |
| RAPL | 45 / 55 / 114 W |
| alimentacao | AC conectado |

**Com `min_perf_pct=100` o driver pede desempenho maximo o tempo todo, e ainda assim a
frequencia fica em 2.678 MHz.** Nao ha o que ajustar no sistema operacional -- ele ja esta
pedindo tudo. A limitacao vive no firmware/EC, que reaplica um perfil conservador ao retomar
e nao o desfaz sozinho.

Todos esses controles sao **somente-root**: alteracao exige privilegio administrativo, o que
esta fora do que um run de medicao faz.

**O que se sabe que funciona:** reboot (comprovado em 22/08 -- restaurou 906 mil).
**O que possivelmente funciona, mais barato:** alternar `scaling_governor` para `powersave` e
de volta para `performance` -- feito pelos autores em 22/08, e o throttling caiu de centenas
de eventos para 8 com os P-cores voltando a 4.267 MHz. Alternar `platform_profile` pode ter
efeito semelhante. Ambos exigem `sudo`.

### A cadeia causal, visivel pela primeira vez

As metricas de aplicacao mostraram como 23% menos clock viram 35% menos vazao:

| | run saudavel | run degradado |
|---|---|---|
| `pool_esperando` (gateway) | **0** (media e max) | **media 139, max 914** |
| tempo dentro do gateway | 245 ms | **2.523 ms** |
| `http_ativas` | media 178 | **media 1.058** |

1. CPU 23% mais lenta
2. consultas ao banco mais lentas
3. as **30 conexoes do pool acabam**
4. 914 threads esperando conexao (`connection-timeout` 5s converte espera em FALHA)
5. servico vai de 245 ms para 2,5 s
6. fila de admissao explode para ~1.000 requisicoes simultaneas

**Correcao de A25:** la ficou registrado que "o pool esta inocente". Isso vale **apenas no
sistema saudavel**. Sob degradacao ele satura e vira gargalo real. O pool nao e a causa -- e o
ponto onde a lentidao vira falha.

### Regra operacional (obrigatoria)

**Reiniciar a maquina antes de qualquer bateria de medicoes.** Duas hibernacoes, duas
degradacoes: -26,3% no monolito (22/08) e -35% no distribuido (23/08). Nenhum ajuste de
software compensa, e o SO nao tem como forcar o boost de volta.

---

## A27. O que este "distribuido" e -- e o que ele NAO e (metodologia, 23/08)

Verificado no codigo em 23/08, e precisa estar declarado porque muda o que a comparacao mede.

### Gateway e ledger COMPARTILHAM o mesmo banco

Nao ha banco por servico. Os tres papeis (`gateway`, `ledger`, `notification`) sao **a mesma
aplicacao**, separados por `hydra.role`, apontando para o **mesmo Postgres**.

**Este e um distribuido de PROCESSAMENTO, nao de DADOS.** A assincronia esta no fluxo -- a
requisicao e aceita, enfileirada e liquidada depois -- nao na propriedade dos dados. Numa
arquitetura de microsservicos "de manual", cada servico seria dono do seu esquema e a
comunicacao seria so por mensagem.

O acoplamento e atenuado na pratica: o ledger **escreve** (`transactions`, `ledger_entries`,
`accounts`) e o gateway apenas **le** (o fallback de idempotencia, A24). Mas continua sendo
um banco unico, e portanto um ponto de contencao unico -- que a medicao confirma: o Postgres
e o servico mais pressionado do distribuido.

### O gateway NAO escreve no banco

```java
// AcceptPaymentService -- o "caso de uso" do gateway, inteiro
public AcceptPaymentResult handle(AcceptPaymentCommand command) {
    UUID transactionId = UUID.randomUUID();
    return new AcceptPaymentResult(transactionId, TransactionStatus.PENDING);
}
```

Ele gera um UUID e devolve. Quem cria a linha em `transactions` e o **ledger**, ao liquidar.

**Consequencia nao notada ate agora:** o `transactionId` que o cliente recebe no 202 **nao
existe em lugar nenhum** ate o ledger processar. Se o gateway responder 202 e o sistema cair
antes da liquidacao, o cliente fica com um identificador de algo que nunca existiu, e sem como
consulta-lo. O 202 promete mais do que o sistema garante naquele instante.

### O que declarar na metodologia

1. **Nao e "banco por servico".** A comparacao mede assincronia de processamento contra
   sincronismo, com a camada de dados **igual** nos dois lados. Isso e uma escolha valida --
   isola a variavel arquitetural -- mas precisa ser dita, porque "distribuido" sugere outra
   coisa.
2. **O Postgres e compartilhado e e o gargalo.** Parte do custo do distribuido vem de dois
   servicos disputarem o mesmo banco com metade da CPU que o monolito da ao dele (1,1 contra
   2,0), porque o orcamento de 4,0 CPU precisa alimentar seis processos em vez de dois.
3. **O `notification` e um stub** (A13): consome 385 MiB e 0,20 CPU -- **16% do orcamento** --
   para chamar um `logger.info` suprimido por `root: WARN`. Puxa o resultado em duas direcoes
   opostas: o custo do distribuido esta **subestimado** (um consumidor real competiria por
   recursos) e o orcamento dele esta **pior aproveitado** do que o numero sugere.
4. **O 202 nao e duravel.** Ele confirma aceitacao, nao persistencia -- nada foi gravado
   quando o cliente recebe a resposta.

---

## A28. As duas arquiteturas mediam coisas diferentes -- e a correcao (23/08)

**Isto invalida retroativamente toda comparacao de latencia feita ate 23/08.**

### O defeito de medicao

| | o que era cronometrado |
|---|---|
| monolito | `processPaymentUseCase.handle()` liquida e devolve **200 OK** -> aceitar **E liquidar** |
| distribuido | publica na fila e devolve **202 Accepted** -> **so aceitar** |

E o k6 parava no 202: nunca verificava se o pagamento saiu. Entao a mediana de 5,4 ms do
distribuido contra 8,9 ms do monolito comparava **aceitacao contra conclusao** -- o
distribuido "ganhava" por estar sendo medido fazendo menos trabalho.

Nao havia como corrigir do lado do cliente: nao existe endpoint de consulta (o unico
`@GetMapping` e `/health`, e ele exige um `@RequestParam` obrigatorio -- codigo morto), e a
linha em `transactions` nascia **no momento da liquidacao**, sem registro da aceitacao.

### A correcao

O **gateway passou a gravar a transacao como `PENDING`** antes de publicar. Com isso:

- `created_at` = aceitacao, `updated_at` = liquidacao;
- **a diferenca entre os dois e a latencia ponta a ponta**, medida no servidor, sem uma
  requisicao a mais e sem tocar no gerador;
- no monolito os dois carimbos coincidem -- resposta correta para um sistema sincrono, e a
  simetria vem de graca.

Validado: uma transacao real fechou em **519,8 ms ponta a ponta**, com 2 partidas e a
invariante intacta. O k6 teria medido ~5 ms para a mesma transacao.

**Ressalva de instrumentacao (23/08):** a tabela `transactions` do **monolito nao tem a coluna
`updated_at`** -- so a do distribuido tem. Entao a latencia ponta a ponta por diferenca de
carimbos so e calculavel no distribuido. No monolito ela e **zero por construcao** (ele
responde 200 OK apos o commit), e o equivalente medido e o tempo de servico do actuator:
**17,05 ms** no run `2026-08-23g`. E assimetria de instrumentacao, nao de comportamento, e
esta registrada no BACKLOG para correcao antes da proxima bateria.

Resolve tambem dois problemas ja registrados: o 202 prometia um `transactionId` que **nao
existia** ate a liquidacao (A27), e o fallback de idempotencia (A24) agora encontra a linha
mesmo antes do ledger processar.

### O bug que a mudanca introduziu -- e so apareceu rodando

O `SettlePaymentService` tinha uma guarda de reentrega:

```java
if (existing != null) { return ...; }   // ja processada, sai
```

Ela bastava quando **so o ledger** criava a linha. Com o gateway gravando antes, ela passou a
encontrar `existing` **sempre** e o ledger **desistia de tudo**: zero liquidacoes, zero
partidas, todas as transacoes presas em `PENDING`.

**E o modo de falha e traicoeiro:** o sistema responderia 202 normalmente, com vazao ate
melhor (o ledger nao faz trabalho nenhum), e nada seria liquidado. Nenhum gate de regime
pegaria. So o gate contabil -- `sum(balance)` e contagem de `COMPLETED` -- denunciaria.

Corrigido: a guarda agora testa o **status**, nao a existencia
(`existing.status() != PENDING`).

### Efeito colateral a declarar

O gateway agora valida a existencia da conta na **aceitacao** (a chave estrangeira de
`transactions` recusa conta inexistente). Antes, conta invalida recebia 202 e falhava depois
no ledger com `AccountNotFoundException`. Agora vira **500**, porque
`DataIntegrityViolationException` nao e tratada no controller.

Nao afeta o teste de carga (todas as contas existem), mas e mudanca de comportamento: o
distribuido ficou mais parecido com o monolito (falha rapido em conta inexistente) pelo
motivo errado -- com o codigo de erro errado.

---

## A29. Controle de admissao implementado e validado (0-ZERO-H, 23/08)

`AdmissionControlFilter`, **identico nos dois sistemas** (ambos usam virtual threads e ambos
tem admissao ilimitada). Semaforo sem espera no `/payment`: ou entra, ou leva 503 imediato.

**Validacao funcional** -- teto de 2, 60 requisicoes simultaneas:

```
 2 x 202    <- as duas vagas
58 x 503    <- recusadas de imediato, corpo ADMISSION_LIMIT
```

**Dimensionamento do default (500)**, a partir do medido em A25:

> Lei de Little, `L = lambda x W`. A 1000 req/s com servico de 245 ms, a concorrencia natural
> e ~245; o medido em regime saudavel foi 178 de media. **500 da ~2x de margem** sobre o
> sustentado, e limita a espera de fila a `N/X = 500/1000 = 500 ms`, contra os 30 s atuais.

Ajustavel por `HYDRA_ADMISSION_MAX` (declarado nos dois composes); `0` desliga.

**O que isto converte:** espera INDETERMINADA (o cliente nao sabe se o pagamento saiu) em
recusa DETERMINADA (nao saiu, pode reenviar com a mesma chave). No run de referencia, 162.584
requisicoes ficaram sem resposta ate o timeout -- **elas ja nao estavam sendo servidas**.
Recusa-las em ~50 ms em vez de pendura-las por 30 s e ganho puro, sem perder transacao.

---

## A30. Perfil realista v2: a assimetria de garantia, medida (23/08)

Primeira bateria com o perfil realista v2 (3 contas quentes a 30%, lojista tambem debitada,
rejeicao por saldo, ate 3 retentativas, reenvio de aceitas apos 300 s, valores variados),
controle de admissao ativo e gateway gravando PENDING. **1000 rps, 15 min, mesma sessao.**

| | **monolito** | **distribuido** |
|---|---|---|
| transacoes | **878.052** | 546.569 |
| **recusa informada ao cliente** | **27.183** | **0** |
| `FAILED` no banco | 0 | **16.080** |
| **`PENDING` orfas** | 0 | **9.077** |
| 503 (recusa rapida) | 1.983 | 373.386 |
| FALHA REAL | **0** | **0** |
| duplicatas | **0** | **0** |
| latencia ponta a ponta | ~0 (sincrono) | **15,4 s media / 107 s p95** |
| `sum(balance)` | exato | exato |

### O achado central: o pagador nao e informado

O monolito recusou **27.183** pagamentos por saldo insuficiente e **informou o cliente** em
todos (4xx, validacao no controller). O distribuido gravou **16.080 transacoes FAILED** e
informou **zero** -- ele valida no ledger, depois de o gateway ja ter respondido 202.

Nao e diferenca de desempenho: e o pagador acreditando que o pagamento foi aceito quando foi
recusado. Este caminho nunca havia sido exercitado porque nenhuma requisicao era rejeitada.

### A latencia que o cliente nao ve

**15,4 s de media e 107 s no p95** entre a aceitacao e a liquidacao, medidos pela diferenca
`updated_at - created_at`. O k6 mediu o 202 em milissegundos. E a lacuna de A28 quantificada:
o cliente percebe resposta instantanea, e a liquidacao leva quase dois minutos no p95.

### Zero duplicatas sob carga

Com **29.985 reenvios de idade media 301,5 s** -- a mesma condicao que em 22/08 produziu
21.547 duplicatas e R$ 4,9 milhoes -- o `UNIQUE` + tratamento de excecao segurou: **zero
duplicatas**, com `sum(balance)` exato. A correcao de A24 esta validada sob carga.

### FALHA REAL zero nos dois -- o controle de admissao funcionou

Nenhuma requisicao ficou sem resposta ate o timeout, nos dois sistemas. Antes do 0-ZERO-H,
o distribuido acumulava de 24 mil a 192 mil requisicoes em espera indeterminada. Elas viraram
recusa rapida: **373.386 respostas 503** em vez de espera de 30 s.

**Limitacao de medicao:** o k6 nao distingue `ADMISSION_LIMIT` de `BACKLOG_FULL` -- ambos sao
503 e caem no mesmo contador. Sabe-se que **os dois ocorreram**: `http_ativas` bateu exatamente
500 (o teto do filtro) e a fila chegou a 19.962 de 20.000 (`x-max-length`). A proporcao entre
eles **nao foi medida**.

### A cadeia que limitou o distribuido -- e e o A6 outra vez

| | |
|---|---|
| CPU do ledger | **25,0% de media** (cota 90%) -- ocioso |
| alarme do broker | **85 de 296 amostras (29%)** |
| publish / deliver | 626/s / 621/s |
| `esperando_lock` no postgres | max **13** |

O ledger nao estava saturado: estava **bloqueado**. Alarme do broker liga -> o
`convertAndSend` dentro do `handle()` trava -> o ledger nao da ack -> a fila nao drena ->
`reject-publish` devolve 503 ao gateway. O acoplamento de A6 continua sendo o fator limitante.

Nota lateral: `esperando_lock` chegou a **13**, contra 0-7 nas versoes anteriores do perfil.
O hot wallet reforcado (3 contas a 30%, com debito) finalmente produziu contencao mensuravel.

---

## A31. Bug introduzido em 23/08: transacoes PENDING orfas quando a publicacao falha

**9.077 transacoes ficaram em `PENDING`** -- nem liquidadas nem falhadas. A fila drenou ate
zero, entao nao sao mensagens perdidas.

**Causa:** a mudanca de A28 fez o gateway **gravar a linha PENDING antes de publicar**. Quando
a publicacao falha com `BACKLOG_FULL`, o `fail()` atualiza o Redis e devolve 503 ao cliente --
resposta correta -- mas **a linha no banco fica orfa em PENDING**.

**Por que importa:** o cliente foi corretamente informado da recusa, mas o banco guarda 9 mil
transacoes aparentemente em andamento. Uma conciliacao as veria como penduradas. E o gate
contabil **nao pega**: nenhum dinheiro se moveu, entao `sum(balance)` fica exato.

E o segundo defeito desta serie que passa por todos os gates de integridade e so aparece
olhando o `status` -- o primeiro foi A24.

**Correcao:** marcar a linha como `FAILED` quando a publicacao falhar, em vez de deixar
`PENDING`. Preferir marcar a apagar: apagar esconderia que houve tentativa; marcar preserva o
rastro com o desfecho correto.

**Sugestao de gate:** acrescentar `select count(*) from transactions where status='PENDING'`
apos a drenagem. Em regime, deve ser zero.

---

## A32. O distribuido consome o dobro de CPU do host e leva o processador a throttling (23/08)

Medido na bateria v4, com o gerador de carga em outra maquina (nao compete por CPU) e
orcamento identico nos dois sistemas (4,0 CPU e ~3 GB de RAM em cotas de cgroup).

| run | usoP | usoE | temp media | eventos de throttle |
|---|---|---|---|---|
| `23k` v4-mono-r1 | 20,4% | 26,6% | 75,0 C | **40** |
| `23m` v4-mono-r2 | 20,4% | 27,3% | 74,9 C | **39** |
| `23o` v4-mono-r3 | 20,6% | 26,4% | 74,1 C | **12** |
| `23l` v4-dist-r1 | 39,8% | 45,1% | 75,9 C | **5.769** |
| `23n` v4-dist-r2 | 39,6% | 43,0% | 75,5 C | **5.809** |
| `23p` v4-dist-r3 | 41,2% | 46,1% | 74,5 C | **4.971** |

Media por sistema: monolito **20,5% P / 26,8% E**, 30,3 eventos. Distribuido **40,2% P /
44,7% E**, 5.516,3 eventos. **1,96x de CPU no P-core, 1,67x no E-core, 182x de throttling.**

> **CORRIGIDO em 24/08 apos auditoria independente.** Eu havia escrito "184x": dividi 5.516
> por 30 em vez de por 30,33. O valor certo e **182x**.

### CORRECAO IMPORTANTE (24/08): a maior parte desse custo esta FORA dos containers

A auditoria recomputou o consumo **dentro dos cgroups**, do `stats.csv`, somando o `cpu_pct` de
todos os containers por instante. O resultado desmonta parte da atribuicao original:

| | dentro dos cgroups | CPU do host | fora dos containers |
|---|---|---|---|
| monolito | 2,11 nucleos | ~2,96 nucleos | 0,85 (29%) |
| distribuido | 2,93 nucleos | ~5,19 nucleos | **2,26 (43%)** |
| **razao dist/mono** | **1,39x** | **1,75x** | |

**Os processos dos dois sistemas consomem 1,39x, nao 1,96x.** Fora dos cgroups a razao e
**2,47x** (2,09 nucleos contra 0,85). O headline "~2x no host" continua certo; o que muda e
**onde** esse custo aparece.

**Isso NAO e artefato de instrumentacao, e a auditoria verificou por que.** Os coletores foram
desenhados para evitar contaminar: o `monitor-dist.sh:35-36` coleta fila e broker pela **API
HTTP de gestao**, com o comentario explicito de que "`rabbitmqctl` sobe uma VM Erlang por
chamada e contamina a medicao"; `redis-cli` e `psql` rodam por `docker exec`, e portanto tem o
custo contabilizado **dentro** dos cgroups. O que o distribuido deixa no host, especifico dele,
sao dois `curl` e dois parsers `python3` a cada 5 s -- despreziveis diante de ~1,2 nucleos de
diferenca.

**O grosso do "fora" e pilha de rede do kernel** -- veth, bridge e softirq dos saltos
`gateway -> broker -> ledger -> notification -> redis`, que o cgroup do container nao
contabiliza -- mais runtime do Docker. **Isso e custo atribuivel a arquitetura, so que invisivel
as cotas.** A divisao fina entre kernel e runtime nao e separavel com os dados atuais.

**Efeito liquido sobre a atribuicao original.** Escrever "e serializacao AMQP e o escalonador do
BEAM" era **estreito demais**, nao errado: mais de um terco do trabalho extra acontece no
kernel, fora de qualquer `docker stats`, e nao em espaco de usuario. A decomposicao **fortalece**
o achado -- ela mostra que o custo e real e sistemico -- ao mesmo tempo que corrige onde ele
mora.

Janela recortada pelo periodo de carga (amostras com uso combinado > 25%), como manda a
regra 4 do handoff. `throttle_pkg` e o **delta** no periodo, nao o acumulado desde o boot
(a leitura do absoluto ja produziu conclusao errada uma vez -- ver A25).

**Duas leituras, ambas verdadeiras.**

1. **E um custo da arquitetura.** Para entregar *menos* trabalho (774 mil contra 879 mil
   transacoes), o distribuido queima praticamente o **dobro** de CPU do host. Nao e artefato
   de cota: as cotas de cgroup sao iguais nos dois. Sao seis processos em vez de dois, com
   serializacao/desserializacao AMQP, um broker Erlang cujo escalonador faz espera ativa, e
   um `notification` que consome recursos para so registrar log suprimido (ver limitacao 1 do
   handoff).

2. **E um confundidor da propria medicao.** O distribuido roda com clock degradado --
   frequencia media dos P-cores **na janela de carga** de 3.646, 3.556 e 3.605 MHz contra
   3.923, 3.942 e 4.009 do monolito, contra 4.400 disponiveis.
   > **CORRIGIDO em 24/08.** A versao anterior citava "3.404 e 3.293 contra 3.862 e 3.329" --
   > numeros que **misturavam janela de carga com media do arquivo inteiro**, violando a regra 2
   > de leitura que este mesmo documento estabelece. O sentido nao muda, mas a diferenca
   > encolhe. Os limites exatos dependem do criterio de recorte: a auditoria, com criterio
   > proprio, achou 3.897-3.998 (mono) e 3.586-3.652 (dist). Parte da diferenca de vazao entre os dois sistemas e, portanto,
   **penalidade termica que o distribuido provoca em si mesmo**, nao capacidade de
   processamento. Nao da para separar as duas parcelas com os dados atuais.

**A reprodutibilidade e o que sustenta o achado:** tres repeticoes independentes de cada
lado. O consumo do monolito e praticamente uma constante (20,4 / 20,4 / 20,6% nos P-cores);
o do distribuido tambem (39,8 / 39,6 / 41,2%). Nao e ruido.

**Historico mais amplo.** Em 20 runs instrumentados de 22 e 23/08: **nenhum run do monolito
passou de 60 eventos** (n=8). Seis dos doze runs do distribuido passaram de 1.500. Ou seja,
o throttling pesado so acontece no distribuido -- mas nao em *todo* run do distribuido, e o
que separa os dois grupos ainda nao esta identificado. Os dois runs de maior vazao do dist
(`23l` e `23n`) estao entre os mais throttled, o que sugere ligacao com trabalho efetivo
realizado, mas isso e hipotese, nao medicao.

**A declarar na metodologia:** os numeros de vazao do distribuido foram obtidos sob
throttling termico do pacote; os do monolito, praticamente sem. A comparacao direta de vazao
subestima o distribuido em magnitude nao medida.

**Como fechar isso, se sobrar tempo:** repetir um par mono/dist com `no_turbo=1` (teto de
frequencia fixo, sem boost). Elimina o throttling dos dois lados e separa capacidade de
penalidade termica. Custa dois runs.

---

## A33. Latencia ponta a ponta: a comparacao existia e havia sido declarada inexistente (23/08)

**Correcao de um erro de analise, registrada porque mudou a conclusao.** Durante a bateria v4
ficou registrado que "a latencia ponta a ponta so existe no distribuido, porque o monolito nao
tem `updated_at`". Isso confundiu **instrumentacao** com **semantica**.

O monolito e **sincrono**: a resposta HTTP so sai depois que o pagamento foi liquidado no
banco. Logo o `http_req_duration` medido pelo k6 **e** a latencia ponta a ponta dele. A coluna
`updated_at` faltando so impede calcular pelo banco -- nao impede medir.

### Os numeros (bateria v4, tres repeticoes de cada lado)

| | p50 | p90 | p95 | p99 | fonte |
|---|---|---|---|---|---|
| mono r1 (`23k`) | 7,7 ms | 11,0 ms | **14,6 ms** | nao coletado | k6 `http_req_duration` |
| mono r2 (`23m`) | 7,7 ms | 10,8 ms | **14,2 ms** | nao coletado | k6 |
| mono r3 (`23o`) | 7,6 ms | 11,5 ms | **14,4 ms** | nao coletado | k6 |
| dist r1 (`23l`) | 139,2 ms | nao coletado | **3.751,1 ms** | nao coletado | banco |
| dist r2 (`23n`) | 190,5 ms | nao coletado | **6.417,8 ms** | nao coletado | banco |
| dist r3 (`23p`) | 543,7 ms | 9.140,1 ms | **23.401,7 ms** | **30.518,8 ms** | banco |

**O monolito liquida em 7,7 ms na mediana; o distribuido leva de 139 a 544 ms. No p95, 14 ms
contra 3,8 a 23,4 segundos.** Tres ordens de grandeza.

### Quatro ressalvas -- o saldo favorece o distribuido, mas nao todas

> **CORRIGIDO em 24/08.** A versao anterior dizia "tres ressalvas, todas favoraveis ao
> distribuido". A auditoria mostrou que a primeira e **neutra** e que **faltava uma quarta**,
> esta sim favoravel ao monolito.

1. **Fontes diferentes:** relogio do cliente (mono) contra relogio do banco (dist).
   **Neutra** -- nao se sabe a direcao do vies, so que existe.
2. **A do monolito inclui a rede** entre as duas maquinas; a do distribuido nao.
   **Favorece o distribuido** (infla o numero do monolito).
3. **A do distribuido cobre so as `COMPLETED`**, excluindo as ~40 mil requisicoes por run que
   nunca obtiveram resposta; a do monolito cobre todas as emitidas.
   **Favorece o distribuido**, e e a maior das quatro.
4. **A do monolito inclui ~6% de respostas rapidas que nao liquidam nada** -- as ~27 mil
   recusas por saldo **mais** as ~29 mil respondidas pela idempotencia no reenvio. Ambas
   puxam os percentis do monolito para baixo. **Favorece o monolito**, em magnitude pequena:
   nao muda ordem de grandeza.

**Uma quinta observacao, nao direcional:** a latencia ponta a ponta do distribuido inclui
liquidacoes ocorridas **durante a drenagem pos-carga**. E comportamento real do sistema, mas
vale declarar que a distribuicao cobre aceitacoes do periodo de carga liquidadas ate o
esvaziamento da fila.

**Saldo:** a comparacao real continua mais desfavoravel ao distribuido do que a tabela mostra,
porque a ressalva 3 domina as demais em magnitude. Mas dizer "todas favorecem o distribuido"
era falso.

### Por que isso importa mais do que parece

O gateway responde `202 Accepted` em ~88 ms de mediana (`http_req_duration` do dist), mas o
dinheiro so se move 544 ms depois, e no p99 leva **30 segundos**. **A assincronia nao elimina
a espera -- ela a esconde e a desloca para fora da metrica que se costuma olhar.** O monolito
nao tem como mentir sobre isso: os 7,7 ms dele ja incluem a liquidacao.

Se o artigo comparar `http_req_duration` dos dois lados sem essa distincao, vai reportar
"88 ms contra 7,7 ms" e concluir que a diferenca e de 11x a favor do monolito.

O numero honesto e um **intervalo sobre os tres pares de runs**, nao um valor unico:
**18x a 71x na mediana** e **257x a 1.651x no p95**.

> **CORRIGIDO em 24/08.** A versao anterior dizia "70x e 1.600x" -- que sao os valores do
> **pior** run do distribuido (r3), apresentados como se fossem o resultado geral. Escolher o
> extremo mais favoravel a propria tese e exatamente o que a regra 5 do PROTOCOLO-EXPERIMENTAL.md proibe.

### Licao de processo

O dado estava em `resultado-stress.json` desde o primeiro run. Eu olhei a ausencia da coluna
no banco e concluí ausencia da medida. **Antes de declarar que algo nao foi medido, conferir
todas as fontes de coleta, nao so a que estava em uso.**

---

## A34. A cauda do monolito varia entre runs, e o p95 nao mostra isso (23/08)

O p50 e o p95 do monolito sao rochosos entre as tres repeticoes (7,6-7,7 ms e 14,2-14,6 ms).
A **media**, nao: 43,4 / 51,1 / 14,2 ms. Media muito acima do p95 e assinatura de cauda pesada.

Como a media e o p95 sao conhecidos, da para **derivar** um piso para a cauda, sem estimar
nada. Se 95% das amostras estao abaixo do p95, elas contribuem no maximo `0,95 x p95` para a
media; o resto tem que vir dos 5% de cima:

    media_da_cauda >= (media - 0,95 x p95) / 0,05

| run | media | p95 | media dos 5% mais lentos |
|---|---|---|---|
| mono r1 (`23k`) | 43,35 ms | 14,62 ms | **>= 589 ms** |
| mono r2 (`23m`) | 51,06 ms | 14,20 ms | **>= 751 ms** |
| mono r3 (`23o`) | 14,19 ms | 14,36 ms | **>= 11 ms** |

**r1 e r2 tinham cauda pesada; r3 nao tinha praticamente nenhuma.** Isso bate com o resto da
evidencia, coletada de forma independente: r1 registrou **357 retentativas** e r2 **485**, com
maximo de 30.000 ms (requisicoes que estouraram o timeout e foram reenviadas com sucesso);
r3 teve **zero** retentativa, maximo de 6.779 ms, e **pico de 450 VUs ativos** contra 1.487 e
1.575 dos outros dois -- ou seja, o sistema devolveu resposta rapido o bastante para o gerador
nunca precisar acumular usuarios virtuais.

> **CORRIGIDO em 24/08.** Dois erros factuais. (a) Escrevi "485 retentativas cada": o r1 teve
> **357**, o r2 teve 485 (`resultado-stress.json`, metrica `retentativas`). (b) Escrevi que
> "os VUs travaram em 1.000", lendo a linha `0000/1000 VUs` do k6 como se `1000` fosse o pico
> de VUs ativos -- e o **teto alocado** naquele instante. O pico real de VUs ativos foi
> **450** (metrica `vus`, valor `max`). A direcao fica ate mais forte: concorrencia 3x menor
> que r1 e r2 (1.487 e 1.575).

**Evidencia independente que corrobora a cauda:** `pool_esperando` maximo de 1.188 / 342 / 79
nos tres runs, na mesma ordem da cauda derivada.

**Adicao quantitativa da auditoria:** os 357 e 485 estouros de 30 s explicam apenas **~40% a
55%** do excesso de media de r1 e r2 sobre r3. **A cauda nao e so os timeouts** -- ha massa
distribuida entre 15 ms e 30 s. Isso reforca a conclusao de A34: o p95 esconde uma regiao
inteira da distribuicao, nao apenas alguns estouros isolados.

**Consequencia para o artigo:** dizer "o monolito responde em 14 ms no p95" e verdade e e
insuficiente. Em dois dos tres runs, os 5% piores levaram em media mais de meio segundo. Um
sistema de pagamentos se julga pela cauda, nao pela mediana.

### Por que o p99 nao existe

Duas omissoes independentes, ambas de instrumentacao:

- **No banco:** a consulta 6 do `coletar-pos-drenagem.sh` pedia so `percentile_cont(0.5)` e
  `(0.95)`. Corrigido em 23/08 21h50 para incluir p90, p99 e p99,9.
- **No k6:** os `summaryTrendStats` estao no padrao (`avg, min, med, max, p(90), p(95)`).
  p99 exige configuracao explicita e **nao foi feita**.

Como o protocolo faz `docker compose down -v` entre runs, os bancos de `23l` e `23n` foram
destruidos: **o p99 desses dois runs nao e recuperavel**. O de `23p` foi extraido depois, com
o banco ainda no ar, e esta em
`runs/2026-08-23p--v4-dist-r3-servidor/latencia-percentis-completos.txt`.

Para o monolito o p99 **nao existe em nenhum run** e nao e recuperavel: nao ha `updated_at` no
schema, e a bateria rodou com `NO_CSV=1` (sem saida bruta do k6, para nao contaminar a
latencia -- ver A-do-csv). So o resumo agregado sobrou.

**Correcao para a proxima bateria:** `summaryTrendStats: ['avg','min','med','p(90)','p(95)','p(99)','max']`
no k6, e `updated_at` no schema do monolito (item 3 do bloco PENDENTE-BATERIA).

---

## A35. O que a bateria v4 sustenta como tese -- e o que ela contradiz (23/08)

> **Aviso de escopo:** isto e mapeamento de afirmacao para evidencia, para os autores
> decidirem o que defender. **Nao e texto de artigo** e nao deve ser copiado como tal.

### A tese original nao e sustentada por este experimento

`docs/ANALISE_HYDRA_PAY_DISTRIBUTED.md:13` registra que a tese posiciona a arquitetura
distribuida/message-first como **"padrao ouro" para sistemas financeiros criticos**, citando
~857-979 TPS sustentado e **p95 entre 11 e 64 ms** com taxa de erro desprezivel.

A bateria v4 mede, sob carga e orcamento identicos:

| | monolito | distribuido |
|---|---|---|
| liquidadas (media de 3) | **879.307** | 752.070 |
| p50 ponta a ponta | **7,7 ms** | 139-544 ms |
| p95 ponta a ponta | **14,4 ms** | 3.751-23.402 ms |
| requisicoes sem resposta | **0** | ~40.300 por run |
| CPU do host (P-core) | **20,5%** | 40,2% |
| throttling termico | **30 eventos** | 5.516 eventos |

**Em nenhuma metrica medida o distribuido ficou a frente.** O p95 alegado de 11-64 ms nao se
reproduz: o medido e de 3,8 a 23,4 segundos.

**Ressalva de justica:** o numero da tese vem da arquitetura anterior (ADR-003) e
provavelmente de execucao com o gerador no mesmo host. **Nao e comparavel** ao que medimos, e
nao deve ser apresentado como se a bateria tivesse "refutado" aquela medicao especifica. O que
se pode dizer e que **este experimento nao sustenta a afirmacao geral**.

### A tese que os dados sustentam

> Sob restricao de recursos, a decomposicao em servicos tem **custo mensuravel e nao
> compensado**. Com o mesmo orcamento de CPU e memoria e a mesma carga, o distribuido entregou
> menos vazao, latencia tres ordens de grandeza pior, e consumiu quase o dobro de CPU do host
> -- sem oferecer, no cenario medido, nenhuma vantagem observavel de disponibilidade ou
> integridade.

Sustentada por: mesma base de codigo; orcamento identico em cotas de cgroup; gerador em
maquina separada por cabo direto; tres repeticoes de cada lado com dispersao de **0,15%**
(mono) e **3,6%** (dist); gates de integridade passando nos seis runs.

### Tres teses secundarias, cada uma com evidencia propria

**T1 -- A assincronia nao elimina a espera; ela a esconde e a desloca.** O gateway responde
202 em ~88 ms de mediana, mas o dinheiro so se move 544 ms depois e, no p99, 30 segundos
depois. O monolito nao tem como esconder: os 7,7 ms dele ja incluem a liquidacao.
Evidencia: A33. **E a tese mais interessante do conjunto**, porque nao e "distribuido e pior"
-- e "distribuido move o custo para onde a metrica obvia nao olha".

**T2 -- Integridade contabil e ortogonal a arquitetura.** Zero duplicatas, invariante exata e
partida dobrada integra nos seis runs, dos dois lados. O que garantiu isso foi **mecanismo**
(lock pessimista, `UNIQUE` em `idempotency_key`), nao estilo arquitetural. Prova pela
negativa: o distribuido ja produziu 21.547 duplicatas e R$ 4,9 milhoes movidos indevidamente
(A24) por defeito de mecanismo. **E a tese mais bem sustentada e a mais desconfortavel**,
porque tira o merito da variavel independente do estudo.

**T3 -- O custo de distribuir aparece onde o orcamento de recursos nao olha.** 1,96x de CPU no
P-core, 184x de throttling, com cota de cgroup identica -- logo nao e alocacao, e trabalho
executado. Evidencia: A32. **Ressalva propria:** isso confunde a medicao de vazao, porque o
distribuido degrada o clock que ele mesmo usa; as duas parcelas nao foram separadas.

### O que os dados NAO permitem afirmar

- Que o distribuido escala melhor horizontalmente -- **nunca rodamos mais de uma instancia**.
- Que ele tolera falhas melhor -- **nunca derrubamos um servico no meio de um run**.
- Que a diferenca de vazao e capacidade de processamento -- parte e penalidade termica de
  magnitude **nao medida** (A32).
- Que qualquer disso vale alem de: 1000 rps, 15 min, uma maquina, n=3.

### Dois fatores que inclinam o experimento A FAVOR do distribuido

Precisam estar na metodologia, porque **fortalecem** a conclusao desfavoravel a ele:

1. **O distribuido foi afinado dezenas de vezes** ao longo desta serie; o monolito,
   praticamente nunca.
2. **O `notification` gasta recursos do orcamento do distribuido para gravar log que o nivel
   de log suprime** (A13). O custo real do distribuido esta, por esse lado, subestimado.

O resultado desfavoravel ao distribuido foi obtido **apesar** de o experimento estar inclinado
ao seu favor.

---

## A36. ~11 mil pagamentos por run liquidam sem o cliente saber (24/08)

Achado da auditoria independente, **verificado por aritmetica propria**. Em todos os tres runs
do distribuido, o banco tem mais transacoes do que o cliente recebeu respostas `202`:

| run | transacoes no banco | `202` recebidos pelo cliente | diferenca |
|---|---|---|---|
| `23l` r1 | 761.729 | 750.870 | **10.859** |
| `23n` r2 | 774.432 | 763.383 | **11.049** |
| `23p` r3 | 789.287 | 778.343 | **10.944** |

**Cerca de 11 mil pagamentos por run, ~1,4% do total, foram gravados no banco sem que o
cliente jamais soubesse.** Estao dentro das ~40 mil `FALHA REAL`: o gateway recebeu a
requisicao, gravou a linha e publicou na fila, mas a resposta nao chegou ao cliente antes do
timeout de 30 s.

**Por que importa mais que os outros numeros de falha.** As outras ~29 mil `FALHA REAL` sao
requisicoes que nao produziram efeito -- o cliente pode reenviar sem risco. Estas 11 mil
**moveram dinheiro**. Um cliente que trate timeout como falha e reenvie sem chave de
idempotencia estavel cobraria em dobro. A idempotencia por `UNIQUE` protege **se** a chave for
reutilizada no reenvio; o k6 reutiliza, um cliente real pode nao reutilizar.

**Nao e defeito do distribuido por ser distribuido** -- e consequencia de nao haver teto de
admissao neste corpus (`HYDRA_ADMISSION_MAX=0`). Com o teto ligado, essas requisicoes teriam
recebido `503` **antes** de o gateway gravar qualquer coisa. E, portanto, argumento direto a
favor do teto adaptativo do bloco `PENDENTE-BATERIA`.

**O monolito nao tem o problema neste corpus:** `FALHA REAL` = 0 nos tres runs, e a contagem
do banco bate com a do cliente (a menos das iteracoes interrompidas no encerramento, ver A34).

---

## A37. O alarme do broker no `23p`: um filtro errado escondeu o dado (24/08)

**Erro meu, encontrado pela auditoria.** Reportei "alarme do broker: 0% nos tres runs" como
evidencia de que a correcao do watermark havia eliminado o gatilho do A6. Para `23l` e `23n` o
numero esta certo. Para **`23p` esta errado**.

O `broker.csv` grava o campo `mem_alarm` com booleanos do Python -- **`True`/`False` com
inicial maiuscula**. Meu filtro testava `== 'true'` em minuscula, entao **nunca casou com
nada** e devolveu zero em todos os runs.

Recontagem com o filtro correto:

| run | amostras | alarme ON | amostras com conexao bloqueada | pico interno |
|---|---|---|---|---|
| `23l` r1 | 207 | 0 (0,0%) | 0 | 251,6 MiB |
| `23n` r2 | 239 | 0 (0,0%) | 0 | 272,7 MiB |
| `23p` r3 | 216 | **2 (0,9%)** | **9, com maximo de 5 conexoes** | **298,1 MiB** |

Os dois alarmes do `23p` foram as 21:36:16 e 21:36:47, com a memoria do broker em 296,8 e
298,1 MiB contra o watermark de 295,6 MiB.

**O que isso muda na conclusao.** A afirmacao forte -- "o watermark corrigido eliminou o
alarme" -- vira uma afirmacao fraca: **reduziu de 29% para entre 0% e 0,9%**. O `23p` foi
justamente o run de maior vazao do distribuido (789.287), e foi nele que o broker voltou a
encostar no teto. **O A6 segue latente, nao resolvido** -- reaparece quando a vazao sobe.

Isso tambem reordena a prioridade do outbox (item 2 do `PENDENTE-BATERIA`): eu havia escrito
que, com o broker bem dimensionado, o outbox "deixa de ser urgente". Com 5 conexoes bloqueadas
no run de maior vazao, a conclusao correta e que **a margem e estreita**, nao que o problema
sumiu.

### A licao de metodo

E a terceira vez nesta serie que **um filtro que nao casa com a codificacao real do arquivo**
produz um zero que parece resultado. Ja aconteceu em `analisar-degradacao.py` (filtros que nao
batiam com o CSV do k6 v2.0). Regra nova: **ao filtrar por valor categorico, imprimir primeiro
os valores distintos da coluna** (`cut -d, -f<n> | sort | uniq -c`). Um zero so e resultado
depois disso.

---

## A38. O teto de 1.500 conexoes: o distribuido satura, o monolito nem chega perto (24/08)

Apontado pela auditoria independente, **rastreado ate a configuracao**. O `http_ativas` do
gateway crava **exatamente 1.500** nos tres runs do distribuido. Nao e coincidencia nem
artefato de medicao: e `server.tomcat.max-connections: 1500`, definido **simetricamente nos
dois sistemas** (`application.yml:99` no distribuido, `application.yml:51` no monolito), com
`accept-count: 100` em ambos.

| | http_ativas media | http_ativas maximo | pool JDBC ativo (media) |
|---|---|---|---|
| mono r1 | 33,6 | 1.192 | 12,1 de 100 |
| mono r2 | 16,8 | 290 | 8,9 de 100 |
| mono r3 | 12,3 | 211 | 9,4 de 100 |
| dist r1 | **483,7** | **1.500** | 14,9 de 30 |
| dist r2 | **390,7** | **1.500** | 12,7 de 30 |
| dist r3 | **398,6** | **1.500** | 12,1 de 30 |

**O distribuido encosta no teto nos tres runs; o monolito so se aproximou uma vez** (1.192 no
r1, justamente o run de cauda pesada -- ver A34) e nas outras duas repeticoes ficou abaixo de
300. A concorrencia media do distribuido e de **12x a 32x** a do monolito.

### Duas consequencias

1. **A frase "o distribuido nao tem backpressure" e imprecisa.** Ele tem um teto rigido de
   1.500 conexoes, mais 100 de fila de accept. O que ele nao tem e **recusa informada**:
   ao encostar no teto, as conexoes seguintes ficam na backlog do kernel ate o cliente
   desistir aos 30 s -- viram `FALHA REAL`, nao `503`. O teto existe; falta a resposta.
2. **O gargalo nao e o banco.** O pool JDBC do distribuido usou 12 a 15 conexoes de 30
   disponiveis, e o do monolito 9 a 12 de 100. **Nenhum dos dois chegou perto de saturar o
   banco.** O que satura no distribuido e a **admissao HTTP**, com 400 requisicoes em voo em
   media contra 12 a 33 do monolito -- coerente com A25 e com a Lei de Little: mesma taxa de
   chegada, tempo de servico muito maior, logo muito mais trabalho simultaneo em curso.

**Nota de metodo:** o valor 1.500 e sua justificativa estao comentados no `application.yml`
desde 02/08, mas nunca tinham sido trazidos para nenhum documento consolidado. Um numero que
so vive num comentario de configuracao e, na pratica, invisivel para quem le os achados.
