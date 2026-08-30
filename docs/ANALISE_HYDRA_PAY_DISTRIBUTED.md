# Relatório de Análise Técnica — hydra-pay-distributed

> Registro técnico da arquitetura do distribuído: contexto do projeto, decisões registradas
> e uma lista de equívocos/riscos identificados com referência a arquivo:linha.
>
> **Documento histórico.** Números e recomendações daqui foram superados; em conflito,
> vale `PROTOCOLO-EXPERIMENTAL.md`.

## 1. Contexto do projeto

Este repositório é um dos dois artefatos experimentais de um TCC (trabalho de conclusão de curso, ensino superior brasileiro) intitulado **"Análise de Performance e Resiliência em Arquiteturas de Pagamentos Instantâneos: Um Estudo Experimental Baseado no Modelo do Sistema de Pagamentos Instantâneos (SPI/PIX)"**, de autoria de Victor Britto Ferreira e Leticia Neves de Oliveira, orientação de Allan Christian Krainski Ferrari.

O trabalho compara duas implementações de um "motor de pagamentos" inspirado no SPI/PIX do Banco Central do Brasil:
- `hydra-pay-monolith` — arquitetura síncrona, monolítica, transações ACID locais (não analisada neste documento).
- **`hydra-pay-distributed`** (este repositório) — arquitetura distribuída orientada a eventos: API Gateway + workers assíncronos via RabbitMQ, cache de idempotência em Redis, PostgreSQL como armazenamento relacional.

Resultados relatados na tese (seção 4) para a versão distribuída sob carga de 1000 VUs: ~857–979 TPS sustentado, p95 de latência entre ~11ms e ~64ms dependendo do teste, taxa de erro desprezível. O texto da tese posiciona a arquitetura distribuída/message-first como "padrão ouro" para sistemas financeiros críticos, com trade-off explícito de CP (monólito) vs. AP/consistência eventual (distribuído), citando o Teorema CAP.

**Importante**: o código-fonte atual no working tree diverge da descrição da tese em pontos relevantes (detalhado na seção 4). A tese descreve uma arquitetura anterior (gateway grava transação PENDING no Postgres, ADR-003); o código está em processo de refatoração para uma arquitetura "message-first" (ADR-004) que ainda não foi commitada.

## 2. Arquitetura atual (código em disco, incluindo mudanças não commitadas)

### 2.1 Papéis (single codebase, 3 roles via `HYDRA_ROLE`)
- **gateway** (`PaymentController`): recebe `POST /payment`, valida idempotência via Redis, valida regras de negócio *em memória* (sem tocar Postgres), gera o UUID da transação, publica um `PaymentCommand` "rico" (com todos os dados necessários para liquidação) no RabbitMQ, aguarda *publisher confirm*, retorna HTTP 202.
- **ledger** (`PaymentCommandListener` → `SettlePaymentService`): consome `payment-commands`, aplica débito/crédito nas contas, grava a transação (já com status final COMPLETED/FAILED — nunca grava PENDING), grava `ledger_entries`, tudo dentro de uma `TransactionTemplate` (transação Postgres local), publica `PaymentNotification`.
- **notification** (`NotificationListener`): consome `payment-notifications` e apenas loga (placeholder — não há persistência nem webhook).

### 2.2 Fluxo (conforme `HYDRA-PAY-DISTRIBUTED.md` já atualizado)
```
Client -> Gateway (HTTP /payment)
       -> Redis (decisão de idempotência)
       -> RabbitMQ (payment command)
          -> Ledger (consome comando)
             -> PostgreSQL (transação + ledger entries + saldos)
             -> RabbitMQ (notification)
                -> Notification (log)
```

### 2.3 Infraestrutura
- Java 21 + Spring Boot 3.4.6, Virtual Threads habilitadas (`spring.threads.virtual.enabled=true`).
- PostgreSQL 16 (Hikari, `ddl-auto: validate`, `schema.sql`/`data.sql` executados via `spring.sql.init.mode=always`).
- RabbitMQ 3.13 com publisher confirms (`correlated`) e filas duráveis.
- Redis 7 (`allkeys-lru`, 150MB) — cache de idempotência.
- Docker Compose com limites de CPU/memória por serviço, ajustados empiricamente para os testes de carga do TCC.

### 2.4 Modelagem de domínio
Hexagonal simplificada: `domain` (records imutáveis: `Account`, `Money`, `Transaction`, `LedgerEntry`, `AccountId`, `IdempotencyKey`, `Currency`, `EntryType`, `TransactionStatus`) → `application/usecase` (interfaces + commands/results) → `application/service` (implementações) → `infrastructure` (web, messaging, persistence, idempotency, config). Sem framework de DDD, mas bem separado.

## 3. Decisões registradas (ADRs)

| ADR | Status no arquivo | Conteúdo | Situação real no código |
|---|---|---|---|
| ADR-001 (tech stack) | Accepted | Java 21, Spring Boot 3.x, PostgreSQL, RabbitMQ | Consistente. |
| ADR-002 (idempotency storage) | **Accepted** (não atualizado) | "Persist idempotency keys in PostgreSQL with a request hash and a response snapshot... Replays return the stored response" | **Contradiz o código atual.** O `IdempotencyManager` não toca mais o Postgres (ver seção 4). Esta ADR deveria estar marcada como Superseded, mas não foi. |
| ADR-003 (async settlement) | Superseded by ADR-004 | Gateway persiste transação PENDING, enfileira comando, ledger finaliza | Corretamente marcada como superada. |
| ADR-004 (message-first gateway) | Accepted | Gateway não acessa mais Postgres; valida em memória; ledger é o único componente que escreve no Postgres, atomicamente (transação + saldo + ledger entries) | É a que reflete o código atual, mas **ainda não foi commitada** (arquivo está `Untracked` no git — ver seção 4). |

A motivação documentada em ADR-004 (linha 7): "Under high load, this synchronous database write [dual-write do gateway] exhausted the HikariCP pool and reduced throughput." — ou seja, a refatoração em curso é uma resposta direta a um gargalo de performance observado empiricamente, coerente com os achados da tese sobre HikariCP como gargalo do cenário monolítico/síncrono.

## 4. Estado do Git — staged vs. working tree

O repositório tem **um único commit real** (`e4e4bc8`, "Initial commit", contendo apenas `.gitignore` e `LICENSE`). Todo o código-fonte está:

- **Staged** (`git diff --cached`): ~82 arquivos novos, representando a implementação completa da arquitetura **ADR-003** (gateway grava PENDING no Postgres antes de publicar).
- **Not staged / working tree** (`git diff`): um conjunto de edições por cima do staged, que implementam a migração para **ADR-004** (message-first) + reformulação da idempotência para Redis-only + ajustes de tuning de infraestrutura. Ou seja, **o repositório nunca teve um commit real da arquitetura "message-first"; ela existe apenas como working-tree diff não commitado.**
- **Untracked**: `docs/adrs/ADR-004-message-first-gateway.md` (o próprio ADR que descreve a mudança em curso ainda não faz parte de nenhum commit nem está staged).

### 4.1 Resumo das mudanças não commitadas (working tree)

1. **`AcceptPaymentService`** (`src/main/java/.../application/service/AcceptPaymentService.java`): removida a dependência de `TransactionRepository`; não grava mais nada no Postgres. Apenas gera UUID e retorna `AcceptPaymentResult(transactionId, PENDING)` em memória.
2. **`SettlePaymentService`**: agora recebe todos os dados da transação via `SettlePaymentCommand` enriquecido (antes só recebia `transactionId` e buscava a transação PENDING no banco). Cria a `Transaction` (com status final COMPLETED/FAILED) e chama `transactionRepository.save()` diretamente — nunca há um estado PENDING persistido no Postgres.
3. **`SettlePaymentCommand`**: expandido de `record(UUID transactionId)` para incluir `debitAccountId`, `creditAccountId`, `amount`, `idempotencyKey`.
4. **`PaymentCommand`** (mensagem RabbitMQ): expandido de `record(UUID transactionId)` para "rich command" com todos os dados de liquidação — é a mensagem que agora carrega o estado que antes vivia no Postgres.
5. **`PaymentCommandPublisher`**: adicionado *publisher confirm* síncrono (bloqueia a thread até `CorrelationData.getFuture().get(timeout)`, default 5s) — reforça a garantia de entrega, mas reintroduz uma espera bloqueante na borda (mitigada por Virtual Threads).
6. **`IdempotencyManager`**: reescrito para depender **apenas** de `IdempotencyCache` (Redis), removendo `IdempotencyJpaRepository`. Usa a string literal `"IN_PROGRESS"` como marcador de estado transiente gravado diretamente no campo `responseBody` do cache Redis.
7. **`UseCaseConfiguration`**: `acceptPaymentUseCase()` não usa mais `TransactionTemplate`/`TransactionRepository` (não há mais transação Postgres no papel gateway).
8. **`application.yml`**: TTL de idempotência de `PT2H` → `PT10M`; Hikari pool configurado explicitamente (30 conexões fixas, `minimum-idle == maximum-pool-size`); `management.endpoints.web.exposure` reduzido de `health,info,metrics,prometheus` para `health,info`; `logging.level.root` de `INFO` → `WARN`; `tracing.enabled: false`; cache de canais/conexões RabbitMQ configurado explicitamente; chave YAML aninhada `hydra.hydra.executor.max-concurrent-threads` adicionada (ver §5.7).
9. **`docker-compose.yml`**: rebalanceamento de CPU/memória entre serviços (Postgres 1.4→0.9 vCPU, RabbitMQ 0.6→0.9 vCPU, gateway 1.1→1.2 vCPU), `HYDRA_DB_POOL_MAX`/`HYDRA_DB_POOL_CONN_TIMEOUT_MS` comentados no serviço gateway, `SPRING_DATASOURCE_HIKARI_MAXIMUM_POOL_SIZE` habilitado diretamente no ledger.
10. **Docs** (`README.md`, `HYDRA-PAY-DISTRIBUTED.md`, `HYDRA-PAY-DISTRIBUTED-RUNBOOK.md`): parcialmente atualizados para refletir o novo fluxo, mas com inconsistências remanescentes (seção 5).

## 5. Equívocos, riscos e inconsistências identificados

### 5.1 [ALTO] Chave de idempotência pode ficar "presa" em IN_PROGRESS sem caminho de recuperação
`PaymentController.acceptPayment` (`src/main/java/io/hydra/distributed/infrastructure/web/PaymentController.java:69-116`): ao dar cache-miss, `IdempotencyManager.evaluate` grava imediatamente o marcador `"IN_PROGRESS"` no Redis com TTL igual a `hydra.redis.idempotency-ttl` (agora **10 minutos**). O bloco `try/catch` do controller só captura `InvalidCurrencyException`, `InvalidTransferException` e `IllegalArgumentException`. Porém `PaymentCommandPublisher.publish()` (linha ~750 do diff, método `awaitConfirm`) lança `IllegalStateException` em caso de nack ou timeout do publisher confirm — **essa exceção não é capturada**, propaga como 500 genérico (não há `@ControllerAdvice`/`@ExceptionHandler` em lugar nenhum do projeto — confirmado via grep), e a chave de idempotência **permanece em `IN_PROGRESS` por até 10 minutos**, retornando 409 `IDEMPOTENCY_IN_PROGRESS` para qualquer retry legítimo do cliente nesse intervalo. Cenário de falha: RabbitMQ sob pressão ou indisponível momentaneamente → cliente recebe 500 → cliente tenta novamente (prática padrão) → recebe 409 por até 10 minutos, mesmo que o pagamento nunca tenha sido de fato processado.

### 5.2 [ALTO] Perda de auditabilidade: nenhum registro de "intenção" sobrevive a um crash entre publish e settle
Antes (ADR-003): o gateway gravava uma transação PENDING no Postgres antes de publicar — havia sempre um rastro em banco, mesmo que o ledger nunca processasse a mensagem. Agora (ADR-004, código atual): se a mensagem for confirmada pelo broker mas o worker `ledger` cair antes de persistir (ou se a fila for perdida por alguma falha operacional não coberta pelos testes), **não existe nenhum registro em PostgreSQL da tentativa** — nem PENDING, nem FAILED. O cliente recebeu 202 e um `transactionId`, mas não há como consultar esse estado no banco (não existe endpoint `GET /payment/{id}` em `PaymentController`). Isso é um trade-off arquitetural real e talvez aceitável, mas **não está documentado como risco/limitação em nenhum ADR** — ADR-004 apresenta apenas os benefícios (elimina dual-write, gateway fica stateless), sem mencionar essa perda de auditabilidade.

### 5.3 [MÉDIO] ADR-002 desatualizada / contradiz o código e a própria documentação
`docs/adrs/ADR-002-idempotency-storage.md` continua com status "Accepted" e afirma que a idempotência é persistida em PostgreSQL — isso não é mais verdade. Além disso, `HYDRA-PAY-DISTRIBUTED.md` tem uma contradição interna: linha 12 diz "PostgreSQL: authoritative data store for accounts, transactions, ledger entries, **and idempotency records**", enquanto a linha 40 do mesmo arquivo diz "Redis... **is the source of truth** for gateway idempotency decisions". `README.md` linha 14 também lista Redis como "(optional)" quando, na prática atual, sem Redis a idempotência simplesmente deixa de existir (não há fallback para Postgres — ver §5.4).

### 5.4 [MÉDIO] "Fallback gracioso" do Redis não preserva a garantia de idempotência
`NoopIdempotencyCache` (`infrastructure/idempotency/NoopIdempotencyCache.java`) é ativado quando `hydra.redis.cache-enabled=false` e simplesmente retorna `Optional.empty()` sempre — ou seja, toda requisição é tratada como nova, mesmo com a mesma `Idempotency-Key`. Os documentos de análise já presentes no repositório (`plan.md` linha 47, `result_.md` linha 73, `result_cached.md` linha 71) descrevem isso como "Fallback gracioso se Redis falhar" e afirmam "Banco de dados continua sendo source of truth (segurança)" — essa afirmação **era verdadeira na arquitetura anterior** (Redis L1 + Postgres L2, com `IdempotencyJpaRepository` ainda em uso) mas **não é mais verdadeira** no código atual: não há mais L2. Se Redis cair em produção, o sistema perde completamente a proteção contra duplo pagamento por retry — isso deveria ser tratado como um risco operacional crítico, não como uma feature seguro.

### 5.5 [MÉDIO] Código morto e classes órfãs deixadas no repositório
- `IdempotencyManager.java` (linhas ~60-145 do arquivo atual em disco) contém **~85 linhas de código comentado** (a implementação anterior inteira, incluindo imports, classe, métodos) deixadas logo abaixo do fechamento da classe ativa. Isso não compila como código mas é ruído significativo — deveria ser removido (o histórico já está no git).
- `IdempotencyJpaRepository`, `IdempotencyRecordEntity`, `IdempotencyState` (`infrastructure/persistence/`) não são mais referenciados por nenhum outro código de produção (confirmado via grep) — ficam como beans Spring Data órfãos.
- Tabela `idempotency_keys` em `schema.sql` (linhas 35-46) continua sendo criada a cada start, mas nunca mais é escrita.
- `TransactionRepository.updateStatus(...)` (`application/port/TransactionRepository.java:15`, implementado em `JpaTransactionRepository.java:55-61`) não tem mais nenhum chamador — `SettlePaymentService` agora sempre usa `save()` com status final já definido.
- `TransactionStatus.REFUNDED` (`domain/TransactionStatus.java`) nunca é produzido em lugar nenhum do código — enum morto ou funcionalidade futura não implementada.

### 5.6 [MÉDIO] Marcador de estado "IN_PROGRESS" implementado como string mágica, não como tipo
`IdempotencyManager.evaluate` (linha 32 do arquivo atual) compara `"IN_PROGRESS".equals(entry.responseBody())` para decidir se uma chave está em processamento. Isso reaproveita o campo `responseBody` (que deveria conter o corpo JSON da resposta HTTP real) como um sinalizador de estado, ao invés de usar um campo dedicado ou o enum `IdempotencyDecision.State` que já existe no próprio código (`IdempotencyDecision.java`). Colisão real é improvável (respostas reais são JSON), mas é um code smell que reduz a segurança de tipos e dificulta manutenção — o padrão anterior (`IdempotencyState` enum, hoje código morto) já resolvia isso corretamente e foi descartado junto com o Postgres.

### 5.7 [BAIXO] Config órfã: `hydra.hydra.executor.max-concurrent-threads`
`application.yml` (linhas 79-81) define uma chave aninhada `hydra.hydra.executor.max-concurrent-threads: 10` — o `hydra:` duplicado dentro do bloco `hydra:` é quase certamente um erro de indentação/copy-paste. Nenhum `@Value`/`@ConfigurationProperties` no código-fonte referencia essa propriedade (confirmado via grep) — é configuração morta, possivelmente vestígio de uma feature de bounded executor para Virtual Threads que nunca foi implementada.

### 5.8 [BAIXO] Documentação de observabilidade não corresponde à realidade
`HYDRA-PAY-DISTRIBUTED.md` linha 54 e `README.md` (implícito) anunciam `/actuator/metrics` e `/actuator/prometheus`. Porém:
- `application.yml` atual expõe apenas `health,info` (`management.endpoints.web.exposure.include: health,info` — reduzido nas mudanças não commitadas).
- `pom.xml` **nunca** incluiu a dependência `micrometer-registry-prometheus` — ou seja, mesmo que o endpoint fosse exposto, `/actuator/prometheus` retornaria 404. Essa é uma lacuna pré-existente, independente da refatoração em curso.
- `tracing.enabled: false` foi adicionado, mas `tracing.sampling.probability: 1.0` continua no arquivo — configuração morta/contraditória residual.
- `logging.level.root` foi rebaixado de `INFO` para `WARN` nas mudanças não commitadas — reduz o valor de "structured logging" citado como diferencial de observabilidade na tese, sem que a documentação mencione essa troca (logging reduzido = menos overhead sob carga, mas também menos rastreabilidade).

### 5.9 [BAIXO] Duplicidade de mecanismo de configuração do pool Hikari
`docker-compose.yml` (serviço `ledger`, working tree diff): a variável customizada `HYDRA_DB_POOL_MAX` (que alimenta `${HYDRA_DB_POOL_MAX:30}` em `application.yml`) foi comentada e substituída por `SPRING_DATASOURCE_HIKARI_MAXIMUM_POOL_SIZE` (relaxed binding nativo do Spring Boot, mesmo valor de destino: `spring.datasource.hikari.maximum-pool-size`). Os dois mecanismos coexistem no arquivo (um comentado, um ativo) mirando a mesma propriedade — funciona hoje porque só um está ativo por vez, mas é uma fonte de configuração confusa/duplicada que facilmente gera bugs de "por que meu env var não tem efeito" no futuro.

### 5.10 [BAIXO] Pool de conexões do gateway provavelmente superdimensionado/inútil na nova arquitetura
Com ADR-004 aplicado, o papel `gateway` não acessa mais PostgreSQL (nem para transação, nem para idempotência). Ainda assim, `application.yml` configura Hikari com `maximum-pool-size: 30` e `minimum-idle: 30` (pool fixo, sempre 30 conexões abertas) sem diferenciar por role — o gateway provavelmente ainda inicializa esse pool (JPA/DataSource autoconfigurado pelo Spring Boot) mesmo sem uso real, desperdiçando conexões que competem com o limite `max_connections=500` do Postgres (reduzido de 1000→500 nas mudanças não commitadas) e com o pool do `ledger`.

### 5.11 [BAIXO] Documentos de resultados (`plan.md`, `result_.md`, `result_cached.md`) descrevem uma arquitetura obsoleta
Os três arquivos markdown na raiz do repo (`plan.md`, `result_.md`, `result_cached.md`) documentam um teste de carga que comparou `NoopCache` vs. `RedisCache` **na arquitetura com Postgres como L2/source-of-truth**, incluindo a recomendação `hydra.redis.idempotency-ttl: PT24H` como "configuração atual (correta)". Isso não corresponde nem à arquitetura de código atual (Redis-only, sem L2) nem ao valor de TTL atual (`PT10M`). Quem consultar esses arquivos como fonte de verdade vai herdar informação desatualizada — recomenda-se ao menos anotá-los como históricos/obsoletos, ou removê-los do controle de versão já que não estão staged (são não rastreados/não mencionados no `git status`, verificar antes de qualquer ação).

### 5.12 [OBSERVAÇÃO] Cobertura de testes é mínima
`src/test/java/.../HydraPayDistributedApplicationTests.java` contém apenas um `contextLoads()` vazio. Não há testes unitários para `SettlePaymentService`, `AcceptPaymentService`, `IdempotencyManager`, nem testes de integração para o fluxo RabbitMQ→ledger. Dado o volume de refatoração arquitetural recente (ADR-003→ADR-004) sem testes automatizados cobrindo os casos de borda descritos acima (§5.1, §5.2), o risco de regressão silenciosa é real.

## 6. Síntese para quem for continuar o trabalho

1. **A refatoração ADR-004 está funcionalmente completa no working tree mas nunca foi commitada.** Antes de qualquer novo trabalho, decidir se essa mudança deve ser commitada como está, ajustada, ou revertida — atualmente o repositório está em um estado "entre duas arquiteturas", com HEAD real vazio e todo o histórico relevante apenas em staged+working tree.
2. **Prioridade de correção, se o objetivo é robustez para o TCC**: §5.1 (chave presa em IN_PROGRESS sem tratamento de exceção) e §5.4 (perda silenciosa da garantia de idempotência sem Redis) são os dois pontos que mais comprometem a alegação de "resiliência" central da tese.
3. **Prioridade de correção, se o objetivo é higiene de repositório antes de commit/PR**: remover código comentado morto (§5.5), resolver a chave YAML órfã (§5.7), sincronizar ADR-002 e a documentação (§5.3, §5.8), e decidir o destino dos arquivos `plan.md`/`result_.md`/`result_cached.md` (§5.11).
4. Nenhum dos achados acima foi testado em runtime (é análise estática de código + configuração); recomenda-se validar §5.1 e §5.2 com um teste de integração que force falha do broker/timeout de confirm para confirmar o comportamento exato do 500 e do estado do Redis.
