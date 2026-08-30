# Backlog — Hydra Pay

Itens identificados mas **não aplicados**, com o motivo do adiamento. Ordem = prioridade.

---

## 0-ZERO-I — IDEMPOTÊNCIA: reativar a dupla escrita? (decisão pendente, NÃO desconsiderar)

**Este item não pode ser esquecido na próxima sessão.** Ver `ACHADOS` A15, A18, A19.

### O estado atual, verificado no código e medido

- Toda a idempotência do distribuído vive **só no redis**. O ledger **não fala com o redis**.
- A chave que o gateway grava diz **"aceitei"**, nunca **"liquidei"** — não é atualizada após
  a liquidação.
- A tabela `idempotency_keys` existe no schema com `unique` e fica **vazia**.
- `transactions` **não tem `UNIQUE`** em `idempotency_key`.
- Medido: **633.624 a 784.805 chaves despejadas** por run de 15 min; com TTL de 10 min,
  `expired_keys = 0` (nenhuma chave chegava ao TTL). Com TTL 5 min + 80mb, subiu para 4.703.
- **Um reenvio após o despejo vira pagamento novo, silenciosamente.**

### A correção já existe, comentada

Dentro de `IdempotencyManager.java` há a versão anterior que, no **cache miss**, consultava o
`IdempotencyJpaRepository`. Reativá-la fecha o buraco. Custo: o que o monolito paga — ~907 mil
inserts + 907 mil updates e **488 MB** de tabela por run.

### Por que o perfil uniforme nunca mostrou isso

Ele gera `crypto.randomUUID()` a cada requisição e **nunca reenvia** — o caminho de reenvio não
é exercitado. **O perfil realista reenvia com a mesma chave e exerceria exatamente isto.**
Rodou uma vez em 19/08 e as métricas do cliente (`outcome_replay`, `outcome_conflito`) se
perderam com o painel web. **Refazer é a forma de tornar o defeito visível em dado.**

### Decisões que dependem dos autores

1. Reativar a dupla escrita? Muda só um sistema — exige aprovação (regra 4 do PROTOCOLO-EXPERIMENTAL.md).
2. Ou manter o redis e **declarar a limitação**, reduzindo o TTL para algo honesto (~30 s é a
   ordem do que a memória sustenta; PT5M já foi aplicado em 20/08).
3. Ou abandonar o redis e jogar tudo no Postgres — os autores cogitaram isso. Contraponto
   medido: o monolito paga esse preço e ainda entrega 894 mil transações no mesmo orçamento.

**NÃO fazer:** lock no redis. O lock protege o saldo, que vive no Postgres; seria um segundo
lock sobre recurso alheio, com duas viagens de rede a mais por transação. Ver A19.

---

## 0-ZERO-J — Investigar o trabalho de banco por transação (A17)

**8,2 buscas de índice em `accounts` por transação** (esperado: 2, do duplo `FOR UPDATE`) e
**4,0 em `transactions`** (esperado: ~1). Zero varredura sequencial; os índices funcionam.

Duas realocações de CPU para o Postgres (0,9→1,0 e 1,0→1,1) **não melhoraram a vazão**, o que
por eliminação aponta para trabalho por transação, não cota. O trabalho estável dele é 74% e os
picos de ~100% são **autovacuum** (ver A20), não saturação.

Exige leitura do caminho de código. **Não corrigir por palpite.**

---

## ASSIMETRIA — `transactions.updated_at` só existe no distribuído (23/08)

Descoberto ao tentar medir latência ponta a ponta no monolito: **a tabela `transactions` do
monolito não tem a coluna `updated_at`**. Só o distribuído tem.

```
ERROR:  column "updated_at" does not exist
```

**Consequência imediata:** a métrica de latência ponta a ponta introduzida em 23/08
(`updated_at − created_at`, ver A28) **só pode ser calculada no distribuído**. No monolito o
equivalente é o tempo de serviço do actuator (`http.server.requests`), medido em **17,05 ms**
no run `2026-08-23g`.

**Por que não é grave para a comparação:** no monolito a latência ponta a ponta é **zero por
construção** — ele devolve 200 OK depois do commit, então aceitação e liquidação são o mesmo
instante. O número que falta é conhecido e é zero.

**Por que ainda assim deve ser corrigido:** é assimetria de instrumentação, e o PROTOCOLO-EXPERIMENTAL.md
(regra 4) pede simetria. Um leitor atento vai perguntar por que só um lado tem a coluna. E
sem ela não dá para escrever a mesma consulta SQL nos dois bancos, o que complica o
`check-contabil.sql`.

**Correção:** acrescentar `updated_at timestamptz not null` ao `schema.sql` do monolito e
preencher com o mesmo valor de `created_at` na gravação. Custo trivial. **Não aplicado no meio
da bateria de 23/08 para não introduzir variável** — fazer antes da próxima bateria.

---

## GATE — incluir contagem de DUPLICATAS no critério de integridade (22/08, urgente)

**Descoberto por medição:** o gate atual (`sum(balance)` exato, zero restart, zero OOM, zero
deadlock) **passou** num run com **21.547 pagamentos duplicados** e **R$ 4.909.730,87** movidos
indevidamente (ver A24).

Ele passa porque cada duplicata é uma transferência **válida** entre contas reais — o dinheiro
sai da conta certa e chega na conta certa. A soma global fecha. O que não fecha é a
**intenção**: uma ordem do cliente virou duas transações.

**Consequência:** todos os runs anteriores do distribuído podem ter tido duplicatas sem que
ninguém percebesse. A conferência foi feita em alguns runs, nunca sistematicamente.

**Correção (uma linha de SQL, adicionar ao gate):**

```sql
select count(*) - count(distinct idempotency_key) as duplicatas from transactions;
```

Critério: **duplicatas = 0**, inegociável, ao lado de `sum(balance)`.

**Nota:** no perfil uniforme as chaves são únicas por construção, então duplicata ali indicaria
outro defeito. É no realista com `REPLAY_RATIO` que o critério tem mordida.

---

## 0-ZERO-K — O perfil realista NÃO exercita idempotência (medido em 22/08)

Na bateria de 22/08 (A23), o perfil realista produziu apenas **179 reenvios no monolito e 329
no distribuído**, sobre ~906 mil requisições cada — **0,036%**. `outcome_replay = 0` nos dois,
zero duplicatas.

**Causa:** a retentativa só dispara quando a requisição original **falha** (`outcome_falha`).
Como quase nada falhou (179 e 329 falhas), quase nada foi reenviado. E quando a original falha,
a chave de idempotência frequentemente nunca chegou a existir — então o reenvio é legitimamente
um pagamento novo, e `replay = 0` é o comportamento **correto**.

**Consequência:** o defeito de A18 (redis despejando 680.454 chaves por run, janela real de
segundos) **continua sem ser testado**. O experimento não o tocou.

**Correção proposta:** reenviar uma fração configurável das requisições **bem-sucedidas**, com
atraso, para que a chave já exista e o reenvio caia no caminho de idempotência. Algo como
`REPLAY_RATIO=0.05` — 5% das aceitas reenviadas após alguns segundos.

O par a observar seria: `outcome_replay` (reenvio reconhecido, correto) contra reenvios que
recebam `outcome_aceito` (= **cobrança dupla**, o defeito). Hoje esse par não tem massa
estatística.

**Isto é pré-requisito para o item 0-ZERO-I** (decidir sobre a dupla escrita): sem exercitar o
caminho, não há dado para justificar a mudança nem para medir seu efeito.

---

## PENDENTE-BATERIA — bateria v4 TERMINOU (6/6, 23/08 21h40). Executar este bloco DEPOIS.

> **Estado em 23/08 21h50:** a bateria v4 fechou com os seis runs válidos e o corpus está
> congelado. Por decisão dos autores, este bloco **não** foi
> aplicado em seguida — fica agendado para uma etapa própria, porque cada item muda o
> comportamento medido e exige bateria nova para valer como número.
>
> **Ordem sugerida, do mais barato ao mais arriscado:** 4 (`.dockerignore`, não afeta
> medição) → 3 (`updated_at` no monolito, só instrumentação) → 5 (registro simétrico de
> recusas) → 2 (outbox do `notification`) → 1 (teto adaptativo, é laço de controle e precisa
> de validação própria antes de entrar em medição).

Decidido em 23/08 às 19h. Estas mudanças **não** entram no meio da bateria — cada uma exigiria
reiniciar os seis runs, e já houve três reinícios hoje. Aplicar em bloco quando a bateria
terminar, e então rodar uma bateria nova.

### 1. Teto de admissão ADAPTATIVO (substitui o fixo)

O teto fixo de 500 está **desligado** (`HYDRA_ADMISSION_MAX=0`) desde 23/08 19h, porque
distorcia a comparação: o mesmo valor produziu **3.077 recusas no monolito e 167.945 no
distribuído**, já que o tempo de serviço dos dois é diferente. Um número fixo é arbitrário
por construção e não pode servir aos dois.

**Desenho:** em vez de fixar a concorrência, fixar a **latência aceitável** e deixar a
concorrência ser consequência — Lei de Little ao contrário. Medir a latência recente e ajustar
o teto por AIMD (cresce devagar quando a latência está boa, encolhe rápido quando passa do
alvo), com piso e teto configuráveis.

**Cuidado:** é um laço de controle e pode oscilar. Precisa de validação própria antes de
entrar numa bateria de medição.

**Consequência de estar desligado agora:** a `FALHA REAL` volta a aparecer — sem o teto, as
requisições que o sistema não consegue servir voltam a esperar até o timeout em vez de receber
503 imediato. É o comportamento anterior ao 0-ZERO-H, e é o baseline honesto até o adaptativo
existir.

### 2. Outbox simples: `notification` consulta o banco em vez de o ledger publicar

Ver A6. O `PaymentCommandListener` consome e publica na **mesma thread**, antes do ack: quando
o broker bloqueia publicadores, os 21 consumidores param juntos.

**Versão simples, sem tabela nova:** `transactions` já é o log. O `notification` passaria a
consultar as `COMPLETED` ainda não notificadas, em vez de receber por fila. Isso elimina a
fila de notificações, quebra o acoplamento e dá função real ao serviço, que hoje é stub (A13).

**Alternativa mais barata, que resolve só o bloqueio:** publicar a notificação num executor
separado, liberando a thread do consumidor para dar ack. Não garante entrega — se o processo
morrer com itens no buffer, somem, e o dinheiro já se moveu.

**Princípio que separa os dois casos:** antes do commit você pode recusar — use fila com
limite. Depois do commit não dá para voltar atrás — use outbox. Por isso **não** aplicar outbox
no gateway → ledger: ali a fila cheia é o backpressure, e outbox removeria a capacidade de
dizer não.

### 3. `updated_at` no schema do monolito

A tabela `transactions` do monolito não tem a coluna; só a do distribuído tem. A latência ponta
a ponta (A28) só é calculável de um lado. No monolito ela é zero por construção, mas é
assimetria de instrumentação e impede escrever a mesma consulta nos dois bancos.

### 4. `.dockerignore` nos dois projetos

Não existe em nenhum. O contexto de build do distribuído é de **67 MB**, dos quais ~400 KB são
usados — o resto é `target/`, enviado e descartado a cada build. O monolito manda 816 KB.
Não afeta medição (o build antecede a carga), mas desperdiça tempo em toda reconstrução.

### 5. Reavaliar o registro assimétrico de recusas

Hoje: o **monolito informa o cliente (4xx) e não grava linha**; o **distribuído grava
`INSUFFICIENT_FUNDS` e não informa** (já respondeu 202). São duas assimetrias sobrepostas —
quem sabe da recusa, e o que fica registrado.

A segunda parece corrigível: o monolito poderia gravar a tentativa recusada, ficando
comparável em registro. A primeira é inerente ao desenho assíncrono e deve ser **reportada
como resultado**, não corrigida.

---

## P-ZERO — Reiniciar a máquina antes de medir (22/08, precede tudo)

Descoberto em 22/08: com **configuração idêntica**, após resume de hibernação, o monolito caiu
**26,3%** (907.118 → 668.871) e o distribuído **7,8%** (906.590 → 835.779). Mediana do monolito
foi de 8,9 ms para 1.746,7 ms.

Causa: throttling por **limite de potência** — 409 eventos com o chip a 58 °C de um limite de
100 —, com governor e EPP em `performance`. Não é térmico.

**Recuperação reprodutível:** alternar o governor para `powersave` e de volta para
`performance` restaura o boost (P-cores voltam a 4.267 MHz; throttling cai de centenas para 8).

**Protocolo obrigatório:**

1. Reiniciar a máquina antes de qualquer bateria de medições.
2. Rodar mono e dist **na mesma sessão, em sequência**, sem hibernar no meio.
3. Conferir `hostcpu.csv` antes de aceitar um run.
4. Nunca comparar runs de sessões diferentes sem confrontar o estado do host.

**Cuidado com a CPU híbrida:** CPU hibrida x86-64 de 12 threads (4 P-cores + 8 E-cores) tem 4 threads P (teto 4.700 MHz) e 8 E (teto 3.500).
Sob carga, ~70% do trabalho cai nos E-cores. **A média de MHz sobre 12 threads é enganosa** —
usar as colunas separadas do `hostcpu.csv`. Ver A22.

Os runs `2026-08-22a` e `2026-08-22b` estão marcados como **inválidos para comparação** entre
arquiteturas (o governor foi ciclado entre um e outro).

---

## PRIORIDADE — ordem de execução decidida em 19/08 (fim da sessão)

Critério: **o que bloqueia o artigo**, com entrega em 30/08 e dois autores com pouca
disponibilidade. O que não bloqueia fica abaixo, mesmo sendo tecnicamente mais interessante.

### P1. Rodar o MONOLITO — o maior buraco da série (bloqueante)

O monolito não roda desde **16/08**. Todos os achados de 19/08 (A6 a A9) são do distribuído.
Sem o par do monolito nas condições atuais **não existe comparação**, e comparação é o objeto
do TCC. Nenhum outro item entrega artigo se este faltar.

Além disso, ele responde uma pergunta que hoje não tem resposta: **o monolito também
dispersa?** O distribuído variou por fator 4 entre runs idênticos. Se o monolito for estável,
essa diferença de *previsibilidade* é resultado publicável por si só — e mais forte que
qualquer comparação de vazão média. Se dispersar igual, o problema é do banco de ensaio e
vale para os dois.

Mínimo: 3 runs uniforme a 1000 rps. Depois, 1 realista.

### P2. Reescrever o gate de validade (bloqueante para a redação)

O gate atual reprova **todo run útil**, inclusive o `00:54`, que é o melhor resultado do
projeto. Separar **integridade** (inegociável: `sum(balance)`, restart, OOM, deadlock) de
**regime** (descritivo: falha, dropped, saturado ou não). Sem isso não há como escrever a
seção de método sem se contradizer.

### P3. Fechar a distribuição do distribuído (2-3 runs uniforme a 30 s)

Já há 4 pontos (857k / 495k / 239k / 208k). Mais 2-3 fecham uma dispersão relatável. É o que
permite escrever "o distribuído entrega X ± Y" em vez de escolher um número — e escolher um
número não é defensável.

### P4. Perfil realista nos dois sistemas, com métricas do cliente íntegras

O realista de 19/08 perdeu `outcome_*`, `retentativas` e `duracao_hot` × `duracao_cold` (o
painel web). É o coração do perfil e continua sem medida. Refazer com `DASHBOARD=0`.

### P5. Alocador do Erlang — só se sobrar tempo, e só com aval

Ver A9: as mensagens são 3,9% da memória do broker; 47% é `reserved_unallocated`. Duas
alavancas, **nenhuma aplicada**:

- `vm_memory_calculation_strategy = allocated` — tira a reserva da conta do watermark.
  **PERIGOSO:** o cgroup continua contando, então o kernel pode matar o container antes de o
  flow control agir — a inversão exata que o `rabbitmq.conf` existe para impedir.
- `RABBITMQ_SERVER_ADDITIONAL_ERL_ARGS` com ajuste de estratégia de alocação e tamanho de
  carrier — ataca a fragmentação na origem em vez de esconder o sintoma. Mais seguro, uma
  linha no compose, reversível.

Nunca foram tocados: `environment` mostra `rss` e `ERL_ARGS` não definido; o histórico do git
não registra alteração.

**Por que P5 e não P1:** muda o objeto medido e só no distribuído. Se aplicado antes de haver
uma linha de base do monolito, perde-se a comparação — que é o que o TCC precisa entregar.

### P6. Correções de código — depois de tudo acima

`0-ZERO-D` (outbox), `0-ZERO-H` (backpressure no gateway). São as correções certas e o
diagnóstico está fechado, mas **o defeito é um resultado**: corrigir antes de reportar apaga o
achado. Se sobrar tempo, um run com a correção vira prova do diagnóstico.

---

## 0-ZERO-D — Publicar a notificação FORA da thread do listener (outbox)

**Origem:** decisão dos autores em 19/08, após o diagnóstico da parada auto-sustentada
(ver `ACHADOS-PARA-O-ARTIGO.md` A6). **Não implementar sem confirmação** — altera só o
distribuído, e o monolito não tem equivalente para espelhar.

### O problema

`PaymentCommandListener.handle()` liquida no banco e publica a notificação **na mesma
thread**, com o mesmo `RabbitTemplate`. Quando o alarme de memória do broker dispara, o
RabbitMQ bloqueia as conexões que publicam; o `convertAndSend` trava no meio do `handle()`,
a thread fica presa segurando a mensagem sem ack, o consumo cessa, a fila não drena e o
alarme não se desliga sozinho. Consumir exige publicar; publicar está bloqueado.

### Por que outbox, e não só "publicar assíncrono"

Isto é um motor de pagamentos: a **saída** do processamento precisa de garantia, não só a
entrada. Publicar em background com descarte sob pressão remove a trava, mas troca-a por
perda silenciosa de notificação — inaceitável pelo mesmo critério que justificou o T-07
(`synchronous_commit=on`): confirmar sucesso e perder o efeito é falha grave.

Desenho pretendido:

1. `handle()` liquida a transação **e grava a notificação numa tabela de outbox, na mesma
   transação do banco**. Commit atômico: ou os dois, ou nenhum.
2. O ack da mensagem de comando acontece logo depois. O consumo **deixa de depender do
   broker aceitar publicação**.
3. Um publicador separado lê a outbox e envia ao broker, marcando o que saiu. Se o broker
   estiver bloqueado, ele espera — sem parar o consumo.

O ciclo não fecha mais: o passo que trava (publicar) sai do caminho que precisa avançar
(consumir).

### Impacto na comparação — ler antes de aprovar

- Muda **apenas** o distribuído. Pela regra 4 do PROTOCOLO-EXPERIMENTAL.md, exige decisão explícita.
- Muda o objeto de estudo: o degrau medido em A6 é hoje um **resultado** do distribuído.
  Corrigir antes de reportar apagaria o achado.
- **Sugestão:** reportar o defeito com a evidência atual e, se sobrar tempo, rodar UM run
  com a correção para mostrar que o degrau some. Aí a correção vira prova do diagnóstico,
  em vez de substituir o objeto medido.
- Custo: tabela nova, publicador novo, e o `data.sql` não muda. Não é trivial.

---

## 0-ZERO-F — Onde vive o outbox, e quem o drena (decidido em 19/08)

**Armazenamento: Postgres, obrigatoriamente.** O outbox vale por uma unica propriedade: a
notificacao e gravada na MESMA transacao que move o dinheiro. Redis fica fora dessa
transacao — commit no Postgres, depois grava no Redis, e uma queda entre os dois passos move
o dinheiro sem notificar. Seria a complexidade do outbox sem a garantia dele. Mesmo criterio
que justificou o T-07.

**Quem drena: o ledger, nao o notification.** Se o notification varrer a tabela, precisa de
acesso ao banco do ledger — dois servicos sobre o mesmo schema, o acoplamento que a
arquitetura distribuida existe para evitar, e dificil de defender no artigo. Com um
publicador em background dentro do ledger, o notification continua consumidor de fila,
**inalterado**, e a mudanca fica contida em um servico.

Custo: polling no banco. O banco tem 94% de ociosidade medida (1,8 conexao ativa de 30) para
absorver.

---

## 0-ZERO-G — Aumentar consumidores NAO resolve (medido, nao suposto)

Descartado em 19/08 com medicao direta durante run travado:

```
canais=124  consumidores=21  unacked_total=5006     (= 21 x prefetch 250)
```

Cada consumidor esta com a janela de prefetch **cheia no teto**. Eles nao estao dando ack,
porque a thread do listener esta presa no `convertAndSend`. O 22o consumidor encheria seus
250 e pararia igual: o gargalo nao e credito de entrega nem paralelismo, e que o ack esta
atras de uma operacao bloqueavel.

Confirmado tambem pelo estado das conexoes: so as de **publicacao** ficam `blocked`
(ledger e gateway); as de consumo ficam `blocking` (candidatas, nunca travadas). O RabbitMQ
nunca bloqueou o consumo — quem parou o consumo foi o codigo do ledger.

Reforco historico: o experimento oposto (prefetch 250 -> 50) ja havia dado tempo ate o
alarme **identico** (10min16s nos dois) com resultado pior.

---

## 0-ZERO-H — Converter espera indeterminada em 503 rapido (backpressure no gateway)

**Origem:** discussao dos autores em 19/08 — "pode custar mais barato dar um (indisponivel)
do que aceitar e perder na latencia".

Desfechos do rep1 (1000 rps, 15 min):

| desfecho | | |
|---|---|---|
| aceito | 227.952 | servido |
| `backlog_full` (503 imediato) | 58.030 | **mecanismo funcionando** |
| FALHA REAL (sem resposta ate o timeout) | **162.584** | categoria a eliminar |

Os 58 mil sao `x-max-length` + `reject-publish` devolvendo 503 na hora: resposta
**determinada**, o cliente reenvia com a mesma `Idempotency-Key` em seguranca.

Os 162 mil sao resposta **indeterminada**: o cliente nao sabe se o pagamento ocorreu — e no
distribuido ele frequentemente ocorreu, porque o gateway devolve 202 e o ledger liquida
depois. Pior estado possivel num motor de pagamentos.

Converter esses 162 mil em 503 rapidos **nao perde nenhuma transacao** (elas ja nao estavam
sendo servidas); troca 30 s de incerteza por ~50 ms de resposta clara.

Causa raiz ja registrada e sem solucao: o gateway nao aplica backpressure proprio, so devolve
503 quando o **broker** recusa. Broker bloqueado (sem recusar, so sem responder) = gateway
pendurado junto.

**Valor para o artigo, independente de implementar:** o distribuido tem um modo de falha
INDETERMINADO que o monolito, sendo sincrono, nao pode ter — quando o monolito satura, a
resposta sempre corresponde ao que aconteceu.

---

## 0-ZERO-E — Isolar por que 16/08 e 19/08 divergem com configuração idêntica

Três runs uniformes de **configuração byte-idêntica** (conferido por `git diff` contra
`1c2594c`):

| run | transações | alarme ON |
|---|---|---|
| `00:54` 16/08 | 856.996 | 5,6% |
| rep1 19/08 | 238.622 | 71,5% |
| rep2 19/08 | 208.216 | 76,1% |

**As duas repetições de 19/08 concordam entre si** (238k e 208k, alarme 71,5% e 76,1%,
44 transições em ambas). Logo **não é ruído aleatório** — é diferença sistemática entre
16/08 e 19/08.

Suspeito principal: **`k6-stress.js` mudou** entre as duas datas (+209/−19 linhas). No modo
uniforme o sorteio e o payload são equivalentes, mas foi acrescentado `timeout: '30s'` nos
params (antes valia o default do k6, 60 s) e tags por requisição.

**Experimento decisivo, barato:** rodar o `k6-stress.js` do commit `1c2594c` (versão antiga,
sem alterações) contra o sistema atual. Se voltar aos ~857 mil, a causa é o script e todos
os números de 19/08 precisam ser refeitos com um gerador só. Se continuar em ~200 mil, a
causa está no servidor/host e o script está inocente.

Fazer **antes** de qualquer outro experimento — enquanto isto não fechar, nenhum número da
série 19/08 é comparável com a série 16-17/08.

---

## SESSÃO 19/08 — mudanças AGENDADAS, em ordem de execução

Cada item é **uma variável, um run**. Foi empilhar mudanças que produziu três diagnósticos
errados em 16/08, e a sessão de 19/08 repetiu o erro (perfil + memória juntos) e gastou um run
inteiro só para desfazer o nó.

### 1. REVERTER a alocação de memória do distribuído — próxima ação

Medido em 19/08: a realocação do commit `331fd5c` **custou 16,8% da vazão** (856.996 → 712.850)
e degradou o p95 de 582 ms para 11,4 s. Mesmo perfil, mesma taxa, mesmo cabo, mesmo gerador —
só os limites mudaram.

| serviço | hoje (ruim) | **voltar para** |
|---|---|---|
| gateway | 825 | **805** |
| ledger | 594 | **632** |
| notification | 380 | **405** |
| postgres | 304 | **250** |
| rabbitmq | 300 | **333** |
| redis | 97 | **75** |

Junto: `rabbitmq.conf` de volta a `vm_memory_high_watermark.absolute = 235MB`.

Depois de aplicar, **rodar o uniforme a 1000 rps** e confirmar que volta aos ~857 mil. Se não
voltar, a hipótese da memória está errada e há outra coisa acontecendo — e isso precisa ser
investigado antes de qualquer outra mudança.

### 2. Só então: postgres → broker (segundo run, uma variável)

Com vazão plena medida, o postgres tem **71,5 MiB parados** (mediana 219,9, máximo 232,5, em
304 de limite). O broker picou em 274,5 num container de 300.

Proposta: postgres 250 → mantém, e o excedente que sobrar do orçamento vai para o rabbitmq.
**Não fazer junto com o item 1.**

Correção de uma afirmação da sessão: **o redis NÃO tem folga** — máximo de 82,8 MiB medido em
vazão plena, contra os 74,5 que estavam sendo usados como referência. A estimativa antiga vinha
do run realista, em que o sistema mal trabalhou.

### 3. Reescrever o gate de validade para runs de SATURAÇÃO

O gate do PROTOCOLO-EXPERIMENTAL.md §4 (`FALHA REAL` < 1%, `dropped_iterations` = 0) foi escrito para medir
**capacidade**. Os runs que interessam são de **saturação**, em que o sistema quebrando é o
objeto de estudo — e por esse critério **todo run útil sai marcado como inválido**, inclusive o
`00:54`, que é o melhor resultado do projeto (1,905% de falha, 40.709 dropped).

Separar dois gates:
- **integridade** (inegociável, vale sempre): `sum(balance)` exato, zero restart, zero OOM,
  zero deadlock, zero conta divergente;
- **regime** (descritivo, não reprova): falha, `dropped_iterations`, saturado ou não.

Fazer antes da redação do artigo.

### 4. Refazer a medição do lado cliente do perfil realista

O run de 19/08 perdeu `outcome_*`, `retentativas` e `duracao_hot` × `duracao_cold` porque o
painel web bloqueia o `handleSummary` (ver `cliente-carga.sh`). A contabilidade do servidor
sobreviveu, mas **a divergência de resposta à retentativa entre as arquiteturas ficou sem
medida** — e ela é o coração do perfil.

### 5. Calibrar o estímulo do hot wallet

`esperando_lock` chegou a 7 e ficou acima de zero em apenas **12 de 617 amostras**. O estímulo
é mensurável mas fraco: com 20% do fluxo sobre 5 contas a serialização não domina. Se o item 1
mostrar que a queda de 78% veio do broker e não da contenção, subir `HOT_RATIO` ou reduzir
`HOT_ACCOUNTS` — e tratar esse run como **calibração**, não medição.

### 6. Instrumentar a decomposição de memória do broker

`monitor-dist.sh` grava `mem_used` mas não a decomposição. A pergunta "o que ocupa o RabbitMQ"
só foi respondida em 19/08 com uma consulta manual, e a resposta é estruturalmente importante
(ver 0-ZERO-C). Acrescentar `/api/nodes/<no>?memory=true` ao `broker.csv`, mais
`message_bytes_ready` no `fila.csv`.

---

## 0-ZERO-C. DISCO NO RABBITMQ — analisado em 19/08, teto BAIXO

Ideia dos autores: aliviar a memória do broker mandando mensagem para disco (lazy queues /
CQv2). Instinto correto, é o lever padrão. **Mas a medição mostra que não resolve aqui.**

Decomposição do nó com as **filas vazias** (RabbitMQ 3.13.7):

| | MiB |
|---|---|
| `reserved_unallocated` | 81,8 |
| `code` | 38,3 |
| `other_system` | 27,6 |
| `other_proc` | 15,1 |
| resto | ~9,9 |
| **total ocioso** | **172,7** |

Watermark em 224,1 MiB → **sobram 51,4 MiB de espaço de trabalho**. `queue_procs` nem aparece.

A conta que decide: a fila bate no teto de 20.000 prontas (`x-max-length`), mais ~5.000
unacked. Um `PaymentCommand` são três UUIDs, valor, moeda e chave, mais o header de tipo do
Spring: **~400 bytes**. 20.000 × 400 B ≈ **8 MB**. Mesmo a 1 KB por mensagem em RAM, 20 MB.

**Mandar mensagem para disco recupera no máximo ~20 dos 51 MiB úteis.** O que ocupa o container
não são as mensagens — é a BEAM: 147,7 MiB de `code` + `reserved_unallocated` + `other_system`
são custo fixo de ter um RabbitMQ ligado, antes da primeira mensagem.

Terceira confirmação da hipótese já refutada em 17/08 ("é a fila crescendo"), agora com a
decomposição na mão em vez de inferência.

**O achado publicável:** um container de 300 MiB é pequeno para o RabbitMQ 3.13 porque o piso
dele é 173 MiB ocioso. Isso é **limite arquitetural dentro do orçamento de 2500 MiB**, não erro
de configuração — e é exatamente o tipo de custo fixo que a arquitetura distribuída paga e a
monolítica não.

---

## ESTADO EM 17/08 — onde paramos

**Ambos os sistemas afinados, mesma carga, mesma rede, mesmo orçamento (4,0 CPU / 2500 MiB).**

| | monolito (23:05) | distribuído (00:54) |
|---|---|---|
| transações | **906.480** | 856.996 |
| falhas | **0,0206%** | 1,905% |
| mediana | 7,71 ms | **5,36 ms** |
| p90 | **10,46 ms** | 74,74 ms |
| p95 | **15,49 ms** | 582,64 ms |
| taxa efetiva | **974,7/s** | 903,03/s |
| `sum(balance)` | exato | exato |
| utilização | ~55% (não saturado) | broker satura aos 14min30s |

**Nenhum dos dois foi levado ao teto**: o monolito porque 1000 rps não o satura; o
distribuído porque o teto dele é temporal (o alarme do broker chega aos ~14 min).

### Próximos passos (decisão dos autores, 17/08)

1. **Escada de carga nos dois** — é o que falta para ter capacidade, não só um ponto.
   O monolito a 1000 rps usa ~55% dos recursos, então o teto dele está bem acima; o
   distribuído já mostra saturação a 1000. A escada dá o número comparável.
2. Provavelmente **não há muito mais a ganhar afinando o distribuído** dentro deste
   orçamento — quatro runs esgotaram os levers de configuração do broker.

### Perguntas de pesquisa levantadas (explicitamente PÓS-TCC)

O argumento a favor de arquitetura distribuída depende de **poder escalar**, o que este
experimento não faz (um container por serviço, orçamento fixo). As perguntas que os
autores querem responder com dados, e que ficam fora do prazo:

- Quais serviços do distribuído precisariam escalar (e quantas réplicas) para bater o
  monolito?
- Jogando **esses mesmos recursos adicionais** no monolito, ele ainda superaria?
- Em que ponto o limite de computação (CPU) impede a arquitetura distribuída de ser mais
  rápida, independentemente de quanto se escale?

Isso muda a natureza do trabalho: sai de "comparação sob orçamento fixo" para "comparação
sob escalabilidade horizontal", que é onde o distribuído teria chance de mostrar vantagem
(resiliência e escalamento seletivo por serviço). **Registrar como trabalho futuro no
artigo**, não tentar dentro do prazo.

---

## 0-ZERO. VALIDADE DA CARGA — o teste não exercita o que o sistema tem de mais crítico

**Levantado pelos autores em 16/08.** Não é ajuste de tuning: é limitação de validade do
experimento inteiro. Decidir o que fazer **antes** dos runs finais.

### O que o `k6-stress.js` faz hoje

```js
const a = Math.floor(Math.random() * 50000) + 1;   // uniforme sobre 50 mil contas
let b = Math.floor(Math.random() * 50000) + 1;
'Idempotency-Key': uuidv4()                        // sempre unica
```

### Consequência 1 — o T-05 nunca é exercitado

Com 50.000 contas e a concorrência observada (8 conexões ativas no monolito afinado), a
chance de duas transações simultâneas tocarem a mesma conta é de **~0,2%**. O
`SELECT ... FOR UPDATE` praticamente nunca bloqueia.

- O gate `sum(balance)` fechando exato **prova muito menos do que aparenta** sob contenção
  quase nula.
- O custo do locking pessimista (espera de lock, serialização) está **não medido**.
- O lost update de 02/08 (+R$ 40 mono, −R$ 10 dist) apareceu **apesar** dessa contenção
  mínima — logo o defeito real era pior e o benefício do T-05 maior do que o registrado.

### Consequência 2 — a idempotência nunca é exercitada no caminho que importa

Chaves sempre únicas ⇒ o Redis nunca dá hit (já registrado no PROTOCOLO-EXPERIMENTAL.md §7, mas a causa
estava subestimada).

O irônico: os dois runs produziram requisições **processadas no servidor que o cliente contou
como falha por timeout** — 8.888 no distribuído, ~6.700 no monolito. Num sistema real esses
clientes retentam com a mesma chave, que é precisamente o cenário para o qual a idempotência
existe. **O teste gera a condição e nunca exercita a resposta.**

### Consequência 3 — não há hot wallet

Motores de pagamento reais concentram fluxo em contas de lojista/liquidação: uma linha recebe
milhares de créditos por segundo e serializa tudo. É o caso canônico de estresse, e é onde as
duas arquiteturas mais deveriam divergir (o assíncrono enfileira e serializa de forma
diferente do síncrono). Hoje o experimento mede **um regime só: vazão sob contenção baixa**.

### Opções, em ordem de valor por esforço

1. **Variante hot wallet** (~10 linhas): uma fração das transações (ex.: 20%) credita uma de
   N contas "lojista". Exercita T-05 de verdade e ataca o regime que hoje falta.
2. **Retry com a mesma chave de idempotência** em timeout: exercita o caminho do Redis e o
   cenário real de reenvio. Poucas linhas.
3. Modelagem de carga realista completa (distribuição de valores, mix de operações,
   sazonalidade): **fora de escopo para o prazo**.

### Custo, para decidir com honestidade

Cada novo perfil de carga **dobra** os runs necessários (mono + dist). Somado ao que já está
pendente (tuning do dist, teto de cada sistema), a fila fica em ~6–7 runs.

**Se não houver tempo**, a saída honesta é declarar o escopo com precisão: *"mede vazão e
latência sob contenção de linha desprezível; não caracteriza comportamento sob hot spot nem
o caminho de reenvio idempotente"* — e **não** afirmar no artigo que o T-05 foi validado sob
carga, porque não foi.

### ✅ Opções 1 e 2 IMPLEMENTADAS em 18/08 — ver `EXPERIMENTO-CARGA-REALISTA.md`

`PROFILE=realista` no `k6-stress.js` (hot wallet + reenvio com a mesma chave), instrumentação
de contenção nos dois coletores, gate de validade reescrito. O perfil `uniforme` é o default e
continua idêntico ao que produziu todos os runs anteriores. **Falta rodar.**

A opção 3 continua fora do escopo, com a exceção registrada abaixo (0-ZERO-B).

---

## 0-ZERO-B. DISTRIBUIÇÃO DE VALORES E CAMINHO DE REJEIÇÃO — adiado, com desenho pronto

**Levantado em 18/08.** Os autores pretendem testar depois; **provavelmente não entra no
TCC**. Fica aqui com o desenho fechado para não ter de redescobrir.

### Correção de uma análise errada minha (18/08)

Argumentei que variar valores dificultaria a checagem contábil. **Está errado.** O invariante
é conservativo por construção — toda transação debita e credita o mesmo valor dentro do mesmo
banco — então `sum(balance)` não depende nem do valor nem do saldo inicial. Variar `amount`
sozinho não quebra nada e custa duas linhas.

Mudar o *seed* também não é caro: a constante aparece em `check-contabil.sql:6` e `:34-39`,
`run-stress.sh:90`, e em texto de documentação. O saldo inicial por conta é derivável do
próprio ID (`substring(a.id::text,1,8)::int`, já que o seed é `lpad(seq,8)`), então a consulta
5 vira um `CASE`.

### O problema real: saldo baixo torna a rejeição uma variável DEPENDENTE

Semear contas com saldo baixo mantendo-as como alvo de crédito no sorteio uniforme faz o saldo
passear aleatoriamente em torno do zero. **Se uma requisição é rejeitada passa a depender da
ordem de chegada** — e o monolito processa na ordem de chegada enquanto o distribuído reordena
pela fila. O mesmo fluxo de entrada produziria taxas de rejeição diferentes nos dois, e como
rejeitar é barato (falha antes de escrever), o sistema que rejeita mais "ganha" vazão. Isso é
exatamente o resultado enganoso que o §2.5 do PROTOCOLO-EXPERIMENTAL.md manda não produzir.

### Desenho que resolve: coorte que SEMPRE falha

Não é "saldo baixo", é uma coorte de N contas semeadas com **saldo 0,00 que nunca são alvo de
crédito** no k6 — só de débito.

- taxa de rejeição = exatamente a fração que o gerador envia (controlada, não emergente)
- sem passeio aleatório, sem dependência de ordem, run reprodutível
- constante do invariante vira `49.500 × 100.000 = 4.950.000.000,00`, igualmente exata
- consulta 5 do `check-contabil.sql` ganha um `CASE` de uma linha

Custo estimado: ~15 linhas entre `data.sql` (dois projetos), `k6-stress.js` e SQL, mais a troca
da constante nos documentos.

### O que esse caminho cobra: assimetria no registro da rejeição

Achado de código, **não corrigir sem decisão dos autores** (§2.4 e §6 do PROTOCOLO-EXPERIMENTAL.md):

| | monolito | distribuído |
|---|---|---|
| `InsufficientFundsException` | sobe até o controller → **422** | capturada no `SettlePaymentService` |
| linha em `transactions` | **nenhuma** | **`FAILED` gravada** |
| quando o cliente sabe | na resposta | nunca (já recebeu 202) |

Com rejeição deliberada no fluxo, as consultas **2 e 6** do `check-contabil.sql` deixam de ser
comparáveis entre os dois sistemas, e "transações concluídas" precisa de definição explícita
por lado. É consequência legítima de cada arquitetura (um decide antes de responder, o outro
depois) e provavelmente **deve ser declarada, não igualada**.

### Decisão

Só vale a pena se o artigo for afirmar algo sobre o caminho de rejeição. Se não for, é
trabalho sem retorno. Posição dos autores em 18/08: **testar depois do TCC**.

---

## 0-QUATER. DISTRIBUÍDO — refazer o dimensionamento com não-heap SOB CARGA

**Aplicar no próximo run do distribuído.** Decisão dos autores em 16/08: as mudanças que
tocam o distribuído ficam pendentes até ele voltar a rodar; o monolito recebeu as
equivalentes na hora.

### O erro que a medição do monolito expôs

A fórmula `heap = limite − não_heap − 60` foi calibrada com não-heap medido **em repouso**.
Medição do monolito **sob carga**, 16/08, `/proc/1/smaps`:

```
não-heap OCIOSO     208,4 MiB
não-heap SOB CARGA  265,5 MiB     ← +57,1 MiB
```

O não-heap cresce ~57 MiB sob carga (buffers de socket por conexão, stacks de carrier
threads, pico de GC). A margem de 60 MiB é quase inteiramente consumida por esse
crescimento — sobram ~20 MiB até o limite do cgroup.

**Isso explica retroativamente o gateway ter batido 100,0% de 805 MiB** no run das 19:02.
Não era peculiaridade do gateway: é a fórmula usando o parâmetro errado.

### O que fazer

1. **Medir o não-heap sob carga** de gateway, ledger e notification (mesmo método:
   `/proc/1/smaps`, achar o mapeamento anônimo cujo `Size` == `-Xmx`, subtrair o `Rss` dele
   do anon total). **Não extrapolar** os +57,1 MiB do monolito — cada serviço tem perfil de
   conexões diferente.
2. Recalcular: `heap = limite − não_heap_SOB_CARGA − 60`.
   Estimativa provisória para o gateway, **a confirmar**: 805 − ~283 − 60 ≈ 460m (hoje 519m).
3. **Auditar a utilização de CPU** do mesmo jeito que foi feito no monolito: comparar o p95
   de cada serviço com o teto alocado. No monolito o app usava 35,2% do que recebeu enquanto
   o postgres passava de 100% — o distribuído nunca passou por essa auditoria.

### Enquadramento (autores, 16/08)

*"O experimento real é extrair o melhor que cada arquitetura oferece."* Ou seja: **não** se
busca configuração idêntica entre os dois, e sim cada lado no seu melhor, dentro do mesmo
orçamento de 4,0 CPU / 2500 MB. Realocação interna é legítima; o que não pode é um lado
receber o esforço de tuning e o outro não. Por isso este item existe: o monolito foi
otimizado em 16/08 e o distribuído precisa da rodada equivalente antes da medição final.

---

## 0-TER. PREFETCH — o lever real do pico de memória do broker (NÃO aplicado)

**Aberto. Uma linha de configuração, mas mexe na vazão do ledger — decisão dos autores.**

O `x-max-length` aplicado em 16/08 **não** teria evitado o alarme observado. `x-max-length`
conta apenas mensagens `ready`; as `unacked` ficam de fora — e foram elas que estouraram a
memória do broker:

```
19:12:59   fila=79      unacked=79      mem=185,8 MB   alarm=False
19:13:04   fila=571     unacked=571     mem=187,4 MB   alarm=False
19:13:08   fila=1798    unacked=1798    mem=210,0 MB   alarm=TRUE   ← disparou aqui
19:14:05   fila=5908    unacked=5000    (prefetch satura)
19:14:35   fila=10325   unacked=5000    ← pico da fila
```

O alarme disparou com **~1.800 mensagens, todas unacked**. Um limite de 20.000 nunca seria
tocado. Mensagem não-confirmada está entregue ao consumidor e **presa na RAM do broker** —
não é paginável para disco.

`unacked` satura em **5.000** = ~20 consumidores × prefetch 250 (default do Spring Boot;
não há `prefetch` no `application.yml`).

**Mudança proposta:**

```yaml
spring:
  rabbitmq:
    listener:
      simple:
        prefetch: 50        # default 250 -> unacked maximo cai de ~5.000 para ~1.000
```

**Trade-off real, por isso não foi aplicado:** prefetch menor reduz o batching de entrega e
pode baixar a vazão do ledger — que hoje sustenta ~977 msg/s. Troca-se pico de memória por
throughput, e a proporção não é conhecida sem medir. Se for aplicado, medir antes/depois na
mesma taxa.

Relação com os outros itens: o `x-max-length` continua válido como rede de segurança contra
backlog descontrolado (o run das 17:39 chegou a 81.454 `ready`), mas **não substitui** este.
São dois problemas distintos — backlog descontrolado e memória presa em unacked.

---

## 0-BIS. CORREÇÃO (16/08, 19h) — o diagnóstico abaixo estava errado

O run `2026-08-16--19-02` repetiu RATE=1000 com **uma única variável trocada**
(`setUsePublisherConnection(true)`, agora compilado). Resultado:

| | 17:39 conexão compartilhada | **19:02 conexão separada** |
|---|---|---|
| transações concluídas | 210.728 | **816.684** (3,9×) |
| falhas no cliente | 54,82% | **5,91%** |
| mediana de latência | 7.011 ms | **5,44 ms** |
| p90 | 29.999 ms | **121,73 ms** |
| pico da fila | 81.454 | **10.325** |
| `No available channels` | 58.440 | **3.347** |
| total de ERROR | 61.670 | **3.607** |
| tempo com `mem_alarm` | quase o run inteiro | **75 s** |

**O que foi previsto e não se confirmou:** estava escrito aqui que a separação de conexões
"NÃO resolve isto sozinha" e que o gargalo real era a fila sem limite. **Errado.** A
separação sozinha levou o sistema de ~120 msg/s para ~977 msg/s na mesma taxa de chegada.

**Mecanismo real** (o anterior atribuía tudo ao alarme do broker): com uma única conexão, as
publicações do ledger disputavam o **mesmo cache de 50 canais e a mesma conexão TCP** que os
consumidores dele. Cada notificação publicada roubava canal do consumo. Isso vale em
**operação normal**, sem alarme nenhum — o alarme era consequência, não causa.

**Corolário para o item 0.A:** os `No available channels` do gateway caíram 94% sem
tocar em `cache.channel.size`. Logo o problema nunca foi o *tamanho* do pool, e sim o
**tempo de posse do canal**: com o broker bloqueado, cada publish segurava um canal por até
5 s (confirm) ou 10 s (checkout). Broker saudável → canais reciclam em milissegundos → o pool
de 50 basta. Confirma a decisão de não subir o `cache.channel.size`, mas por outro motivo.

---

## 0. Achados do run de saturação de 16/08 (RATE=1000) — três itens abertos

> **Ler o 0-BIS acima antes.** O diagnóstico desta seção foi parcialmente refutado pelo run
> das 19:02. Mantida como registro do raciocínio e dos números do run das 17:39.

Evidência: `runs/2026-08-16--17-39-cabo-rate-1000-dist-servidor/manifest-servidor.md`.

**Correção de terminologia:** as primeiras leituras em tempo real deste run foram descritas
como "deadlock" e com vazão de "105 msg/s". Ambas erradas. **Não é travamento** — o sistema
progride e se recupera sozinho quando a carga cessa (fila zerou às 18:13:13, alarme apagou
sozinho). A vazão real do ledger sob o alarme foi **~120 msg/s durante a carga** e
**~199 msg/s na drenagem**, contra os 800/s que ele sustentava no run de 04/08. É colapso
de vazão para ~1/4 da capacidade, não parada.

---

### 0.A — GATEWAY: sem limite de concorrência antes de publicar (**58.440 erros**)

O erro mais frequente do run, e **independente do broker**:

```
No available channels
  at CachingConnectionFactory.obtainPermits
  at PaymentCommandPublisher.publish(PaymentCommandPublisher.java)
  at PaymentController.acceptPayment
```

`cache.channel.size: 50` com `checkout-timeout: 10000ms`. Milhares de virtual threads
disputam 50 canais, esperam até 10 s e falham. O gateway aceita requisição que não tem canal
para escoar. Memória do gateway chegou a **100,0%** (805/805 MiB) — threads empilhadas.

O comentário no `application.yml` (linhas 46–52) já previa isto em 02/08: *"o gargalo real é
a falta de limite de concorrência em `PaymentCommandPublisher.publish()` — nenhum
semáforo/bulkhead antes de bloquear em `awaitConfirm`"*. O run confirmou com número.

**Não tentar subir o `cache.channel.size`**: já foi feito e falhou — 200 trocou "esgota
canal" (50) por "estoura heap" (200). A correção é um semáforo/bulkhead antes do `publish()`,
com rejeição rápida (503) em vez de espera de 10 s. **Requer aprovação: é mudança de código
e altera o comportamento medido.**

---

### 0.B — LEDGER + RABBITMQ: o flow control estrangula quem drena

```
1. ledger não vence 1000/s      →  fila cresce (1.000 msgs em 14 s; pico 81.454)
2. broker passa de 209,8 MiB    →  mem_alarm = true
3. flow control bloqueia publicadores — INCLUSIVE o ledger
4. vazão do ledger cai de ~800/s para ~120/s
5. exatamente quando ele mais precisava drenar
```

Confirmado por inspeção: com o alarme ativo, a conexão do ledger (172.20.0.6) estava
`blocked`. O ledger publica em `payment-notifications` na mesma thread em que consome
`payment-commands`, então bloquear a publicação estrangula o consumo.

**Já aplicado em 16/08 (não valida ainda):** `template.setUsePublisherConnection(true)` em
`MessagingConfiguration.java`. Separa a conexão de publicação da de consumo. **Não compilado
nem reconstruído** — validar no próximo ciclo.

**Não resolve sozinho**, e isso precisa ficar claro: a thread do listener continua parando
dentro do `convertAndSend`, porque o alarme bloqueia publicação em *qualquer* conexão. É
higiene necessária, não cura. **Verificação empírica após o rebuild:** devem aparecer
**4 conexões** no `/api/connections` em vez de 3 (o ledger passa a ter uma de consumo e uma
de publicação).

O defeito de fundo não é a falta de gradação do alarme — é que ele **não distingue direção
de fluxo**. Bloqueia quem alimenta e quem esvazia igualmente. O desenho correto bloqueia a
entrada e nunca o caminho de drenagem.

Opções, em ordem de honestidade arquitetural:

1. **Limitar a fila** (`x-max-length` + `overflow: reject-publish`): gateway recebe nack e
   responde 503. Converte backlog silencioso em backpressure explícita na borda.
2. **Fila lazy / classic v2**: mensagens para disco, memória do broker não estoura. Move o
   teto, não cria backpressure.
3. Subir o watermark: só muda o lugar do precipício.

**Por que isto é questão de validade, não só de robustez:** a opção 1 é o análogo do
`server.tomcat.max-connections` que o **monolito já tem** desde 02/08. Hoje o monolito tem
controle de admissão e o distribuído não tem nenhum — o que **favorece o monolito** na
comparação. Ver a memória `hydra-pay-gateway-no-backpressure`.

**Posição dos autores (16/08):** trazer para análise, *"talvez tenha de ser implementado,
inclusive por uma questão de justiça"*. **Não implementar sem decisão explícita.**

---

### 0.C — COLETOR: não registra o estado do broker

`monitor-dist.sh` grava profundidade de fila mas **não** `mem_used` / `mem_alarm` do nó
RabbitMQ. Por isso não foi possível datar o instante exato em que o alarme ligou e desligou
no run de 16/08 — só confirmá-lo em amostras pontuais (true às 18:09, false às 18:19).

Sem isso não dá para correlacionar o início do colapso de vazão com o disparo do alarme, que
é a relação central do achado 0.B.

**Adicionar `/api/nodes` ao laço do coletor** (`mem_used`, `mem_limit`, `mem_alarm`,
`disk_free_alarm`) antes do próximo run de saturação. Custo: uma chamada `curl` no laço que
já existe.

---

## 1. `rabbitmqctl` → API HTTP no `servidor-coletar.sh` (linha 27)

**Status:** aprovado em conceito, adiado para a próxima sessão (16/08).
Não aplicar no meio de um run.

O laço de drenagem chama, a cada 10 s e até 120 vezes:

```bash
FILA=$(docker compose exec -T rabbitmq rabbitmqctl list_queues name messages --quiet ...)
```

**Problema:** cada `rabbitmqctl` sobe uma VM Erlang dentro do container do RabbitMQ
(0,8 CPU / 290 MB) — e isso acontece *durante a drenagem*, que ainda faz parte da janela
medida, porque o ledger continua consumindo a fila. Contamina o fim da medição.

**Troca (uma linha):**

```bash
FILA=$(curl -s -m 4 -u guest:guest http://localhost:15672/api/queues 2>/dev/null \
  | python3 -c "import sys,json; print(next((q.get('messages',0) for q in json.load(sys.stdin) if q['name']=='hydra.payment.commands'),0))" 2>/dev/null)
```

**Urgência baixa:** o coletor server-side já grava a profundidade das duas filas a cada 5 s
pela API HTTP, então a curva de drenagem existe limpa de qualquer forma. A troca serve para
o `drenagem.csv` do próprio script parar de sujar a cauda do run.

---

## 2. Poda manual de volumes órfãos (~507 MB)

O passo `[5/5]` do `servidor-coletar.sh` poda **imagens dangling e build cache**, mas
**não volumes** — de propósito: `docker volume prune -a` remove volumes nomeados fora de
uso, e o volume do Postgres é nomeado. Se o script rodasse com o ambiente derrubado,
apagaria o dado contábil do run, o mesmo risco irrecuperável do `down -v`.

O script apenas **lista** os órfãos em `limpeza-disco.txt`. A poda é manual e deliberada,
com o ambiente de pé.

---

## 3. Validar o heap do monolito — ✅ RESOLVIDO em 16/08

Não-heap do monolito medido via `/proc/1/smaps` (a imagem não tem `jcmd`): **222,3 MiB** com
as 400 conexões abertas, **208,4 MiB** depois do `minimum-idle: 0`. Em linha com o
distribuído (209,9–229,9 MiB) — a fórmula vale para os dois.

Aplicado: `Xmx 768m → 740m` (`1024 − 222,3 − 60 = 741,7`), mesma regra e mesma margem de
60 MiB do distribuído. A margem real saiu de **33,7 MiB para 75,6 MiB**. A regra de
percentual ("mono 3/4, dist 2/3") foi abandonada — percentual é fisicamente errado em
container pequeno, porque o não-heap não escala com o heap.

Junto: `minimum-idle: 0` no monolito (as conexões devem crescer sob demanda; o **teto** de 400
segue diferente do distribuído de propósito, decisão dos autores em 16/08 — as duas
arquiteturas operam de forma distinta) e **healthcheck no app**, que era o único serviço dos
dois sistemas sem nenhum.

Efeito colateral medido: o postgres do monolito caiu de **702 MiB para 74,5 MiB em repouso** —
as 400 conexões ociosas custavam ~630 MiB de backends.

### (registro do estado anterior)

O `-Xmx768m` do monolito nunca foi conferido contra a fórmula
`heap = limite − não-heap medido − margem`, que foi aplicada aos serviços do distribuído em
02/08. Folga para não-heap por serviço:

| serviço | limite | Xmx | sobra |
|---|---|---|---|
| dist gateway | 805M | 519m | 286M |
| dist ledger | 650M | 360m | 290M |
| dist notification | 430M | 128m | 302M |
| **mono app** | **1000M** | **768m** | **232M** |

O monolito tem a menor folga do setup (~12 MB acima do não-heap medido de ~220 MiB), e
provavelmente a maior demanda de não-heap: pool Hikari de 400 conexões e os três papéis num
JVM só. **Hipótese não medida** — medir o não-heap real sob carga antes de aceitar o 768m.

Qualquer mudança de heap tem que ser compensada no outro sistema, ou destrói a comparação.

---

## 4. Monolito nunca foi medido em condição válida

Todos os números do monolito são da era **WiFi degradado + `--out csv` ligado**. Nenhum
ponto dele é comparável aos do distribuído medidos no cabo. Refazer do zero.

---

## 5. Escada de carga no cabo

Os pontos de 200/400/600/800/1000 foram medidos em condições de rede diferentes entre si —
nenhum par compartilha configuração. Refazer a escada inteira sobre o cabo, se sobrar tempo.
