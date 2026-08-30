# Hydra Payment System - Design System

This document outlines the architectural principles, design patterns, and foundational decisions that shape both Hydra Pay Monolith and Hydra Pay Distributed.

## Architectural Layers

All projects follow **Clean Architecture** with strict separation of concerns:

```
┌─────────────────────────────────────────┐
│         Web / REST Controllers          │  ← Entry point, HTTP handling
├─────────────────────────────────────────┤
│      Application Layer (Use Cases)      │  ← Orchestration, commands
├─────────────────────────────────────────┤
│          Domain Layer (DDD)             │  ← Business logic, invariants
├─────────────────────────────────────────┤
│    Infrastructure / Persistence        │  ← DB, messaging, external APIs
└─────────────────────────────────────────┘
```

**Key principle**: Domain layer has zero Spring dependencies. Business logic is portable and testable.

## Domain-Driven Design (Tactical)

### Aggregates
- **Account**: root aggregate managing account state and invariants (e.g., balance cannot go negative).
- **Transaction**: root aggregate tracking payment state.
- **LedgerEntry**: value object representing immutable debit/credit movements.

### Value Objects
- **Money**: amount + currency with validation (e.g., max 2 decimal places for BRL).
- **AccountId**: UUID wrapper for type safety.
- **IdempotencyKey**: UUID wrapper with length validation (1–80 chars).
- **Currency**: enum (BRL only in current scope).

### Entities vs Value Objects
- **Aggregates & Entities**: mutable, have identity, mapped to DB tables.
- **Value Objects**: immutable, no identity, validated at construction, reusable across aggregates.

### Exceptions
Domain exceptions are unchecked and extend `RuntimeException`:
- `InsufficientFundsException`
- `InvalidTransferException`
- `InvalidCurrencyException`
- `AccountNotFoundException`

## Core Patterns

### Idempotency
**Problem**: Retried requests could process payment twice.

**Solution**:
1. Client provides `Idempotency-Key` header (UUID or other unique identifier).
2. Server stores `(key, request_hash, response_snapshot, state)` on first request.
3. On subsequent requests:
   - **Same key + same hash**: return cached response (fast path).
   - **Same key + different hash**: reject with 409 Conflict.
   - **New key**: proceed with processing.

**Storage**:
- **Source of truth**: PostgreSQL `idempotency_keys` table with unique constraint.
- **Cache layer** (distributed only): Redis stores completed responses for 24h TTL.

### Double-Entry Ledger
**Problem**: Money is created/destroyed by bugs or rounding errors.

**Solution**:
- Every transaction creates two `LedgerEntry` records: DEBIT (source account) and CREDIT (destination account).
- Total debits must equal total credits at settlement time.
- Ledger is immutable; no deletions or updates, only inserts.

**Guarantees**:
- Money never disappears.
- Audit trail is complete.
- Reconciliation is trivial (sum debits vs sum credits).

### Request Validation
All input validation occurs in the **Application Layer** before Domain Logic:
- Currency validation.
- Amount format validation (BigDecimal scale check).
- Account existence check.
- Balance sufficiency check (in monolith).

**Fail fast**: validation errors return 400/422 immediately without side effects.

### Error Handling
- **Domain exceptions** (e.g., `InsufficientFundsException`) indicate business rule violations → 422 Unprocessable Entity.
- **Validation exceptions** (e.g., `InvalidCurrencyException`) indicate bad input → 400 Bad Request.
- **Idempotency conflicts** → 409 Conflict.
- **Structured errors**: all error responses include code, message, and correlation ID for tracing.

## Communication Patterns

### Monolith (Synchronous)
- Single HTTP transaction boundary.
- Domain logic → Ledger → Response.
- Instant feedback to client (success or failure).

### Distributed (Asynchronous)
- **Gateway** returns 202 Accepted immediately; settlement continues in background.
- **RabbitMQ Commands** (gateway → ledger) with durable queues and dead-letter handling.
- **RabbitMQ Notifications** (ledger → notification) for completed/failed events.
- **Correlation ID** propagated through MDC and message headers for end-to-end tracing.

## Persistence Strategy

### Entity Mapping
- One-to-one mapping between domain aggregates and JPA entities.
- Repositories implement domain ports (interfaces), abstracting Spring Data.
- Load aggregates, not entities; repositories handle reconstruction.

### Transaction Boundaries
- **Monolith**: single `@Transactional` wraps the entire use case.
- **Distributed**:
  - **Gateway**: transaction ends after DB write + queue publish.
  - **Ledger**: transaction per command consumption.

### Schema Evolution
- `schema.sql` contains DDL.
- `data.sql` contains seed accounts for testing.
- `hibernate.ddl-auto: validate` in production.

## Configuration & Environment

### Profiles
- **Default** (production): PostgreSQL + RabbitMQ (distributed) or PostgreSQL (monolith).
- **Test**: H2 in-memory database, RabbitMQ disabled.

### Externalization
All sensitive/deployment-specific values are environment variables:
- Database URL, user, password.
- Message broker host/port.
- Redis host/port.
- Service role (gateway, ledger, notification).

**No secrets in code**: credentials are injected at runtime.

## Observability

### Logging
- JSON structured logging via logstash encoder.
- Log level: INFO (root), DEBUG for troubleshooting.
- Every log entry includes: timestamp, version, message, logger name, thread name, level, service name.

### Tracing
- Micrometer Tracing with Brave bridge.
- Correlation ID (X-Correlation-ID header) propagated via MDC across services.
- Spans exported for distributed tracing backends.

### Metrics
- Actuator exposes: health, metrics, Prometheus format.
- Custom metrics: payment success/failure rate, idempotency hit/miss ratio.

## Code Organization

### Package Structure (per layer)
```
io.hydra.{monolith|distributed}
├── domain/              # Aggregates, value objects, exceptions
│   ├── Account.java
│   ├── Transaction.java
│   ├── LedgerEntry.java
│   ├── Money.java
│   └── Currency.java
├── application/
│   ├── usecase/         # Command + result + port interfaces
│   │   ├── ProcessPaymentCommand.java
│   │   ├── ProcessPaymentResult.java
│   │   └── ProcessPaymentUseCase.java
│   ├── service/         # Domain service, app coordination
│   │   └── ProcessPaymentService.java
│   └── port/            # Repository interfaces
│       ├── AccountRepository.java
│       └── TransactionRepository.java
├── infrastructure/
│   ├── persistence/     # JPA entities, repositories
│   │   ├── AccountEntity.java
│   │   ├── JpaAccountRepository.java
│   │   └── IdempotencyRecordEntity.java
│   ├── web/             # Controllers, DTOs, filters
│   │   ├── PaymentController.java
│   │   ├── PaymentRequest.java
│   │   └── PaymentResponse.java
│   ├── idempotency/     # Idempotency logic
│   │   ├── IdempotencyManager.java
│   │   └── IdempotencyCache.java
│   ├── messaging/       # (Distributed only) RabbitMQ
│   │   ├── PaymentCommand.java
│   │   ├── PaymentCommandPublisher.java
│   │   └── PaymentCommandListener.java
│   └── config/          # Spring configuration, conditional beans
│       └── UseCaseConfiguration.java
└── HydraPayApplication.java
```

### Naming Conventions
- **Domain objects**: singular, no suffix (e.g., `Transaction`, `Account`).
- **Value objects**: same (e.g., `Money`, `AccountId`).
- **Aggregates**: same (e.g., `Account` is root).
- **Services**: `{Domain}Service` (e.g., `ProcessPaymentService`).
- **Use cases**: `{Action}{Domain}UseCase` (e.g., `ProcessPaymentUseCase`).
- **Commands**: `{Action}{Domain}Command` (e.g., `ProcessPaymentCommand`).
- **Results**: `{Action}{Domain}Result` (e.g., `ProcessPaymentResult`).
- **Repositories**: `{Domain}Repository` (interface), `Jpa{Domain}Repository` (impl).
- **Controllers**: `{Domain}Controller` (e.g., `PaymentController`).

## Design Trade-offs

### Why Double-Entry?
- **Pro**: Audit trail, reconciliation, immediate correctness verification.
- **Con**: Slightly more storage, two DB inserts per transaction.
- **Decision**: Pro outweighs con in financial systems.

### Why Monolith + Distributed?
- **Monolith**: simpler to test/reason about, no distributed system complexity.
- **Distributed**: scales gateway horizontally, independent ledger/notification scaling.
- **Decision**: thesis compares both; each has merit depending on load.

### Why PostgreSQL + RabbitMQ + Redis?
- **PostgreSQL**: transactional guarantees, idempotency as first-class.
- **RabbitMQ**: durable queues, dead-letter exchange, standard messaging.
- **Redis**: optional cache layer for hot idempotency keys; fallback is DB.
- **Decision**: proven stack for financial systems at scale.

### Why 202 Accepted (Distributed)?
- **HTTP 200**: implies settled (client might assume funds moved).
- **HTTP 202 Accepted**: implies request accepted, processing ongoing.
- **Decision**: semantically correct and prevents client misunderstanding.

## Testing Strategy

### Unit Tests
- Domain objects and value objects tested in isolation (no Spring).
- Use case services tested with mocked repositories.

### Integration Tests
- Spring test context with H2.
- Full flow: request → idempotency → domain logic → persistence.

### Test Profile
- `application.yml` in `src/test/resources` overrides production config.
- H2 in-memory DB, RabbitMQ disabled, Redis disabled.

## Security Considerations

- **No authentication/authorization** in current scope (thesis POC).
- **Input validation** on all endpoints.
- **Structured error responses** do not leak system internals.
- **Idempotency key length validation** prevents injection attacks.
- **BigDecimal** used for monetary amounts (no floating-point rounding errors).

## Performance Tuning

### Monolith
- Single DB transaction; latency = DB round-trip time.
- Virtual threads enabled (`spring.threads.virtual.enabled: true`) for high concurrency.

### Distributed
- Gateway latency = idempotency check + DB write + queue publish.
- Ledger latency = async; no impact on client response.
- Redis cache hits eliminate DB lookups for repeated idempotency keys.

## Future Enhancements

1. **Distributed tracing**: integrate with Jaeger or Zipkin.
2. **Circuit breaker**: Resilience4j for RabbitMQ failures.
3. **Rate limiting**: per account or per API key.
4. **Dead-letter queues**: move failed messages to DLQ for manual inspection.
5. **Webhook notifications**: instead of just logging notifications.
6. **Audit logging**: separate audit trail database.

