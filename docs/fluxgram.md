# Skill: @project-documentation

## Objective
Act as a Technical Writer and Academic Advisor for Project Hydra. Ensure all architectural changes, feature designs, and performance benchmarks are documented using professional software engineering standards (ADRs, RFCs) and mapped to the TCC thesis requirements.

## Projects

### 1. Design System (cross-cutting)
**Primary doc**: `DESIGN-SYSTEM.md`
- Keep architecture principles aligned across monolith and distributed.
- Update this document whenever a decision affects both implementations.

**Mermaid flowchart — Clean Architecture layers**
```mermaid 
flowchart TB 
    Client[Client] --> Web[Web / REST Controllers]
    Web --> App[Application Layer / Use Cases]
    App --> Domain[Domain Layer / DDD]
    Domain --> Infra[Infrastructure / Persistence]
    Infra --> DB[(PostgreSQL)]
```

### 2. Hydra Pay Monolith
**Primary docs**: `hydra-pay-monolith/README.md`, `hydra-pay-monolith/HYDRA-PAY-MONOLITH.md`

**ADRs**
- When a design choice changes, create: `hydra-pay-monolith/docs/adrs/ADR-XXX-short-title.md`
- Template: Title, Status (Proposed/Accepted/Superseded), Context, Decision, Rationale, Consequences.

**RFCs**
- Before complex mechanisms, create: `hydra-pay-monolith/docs/rfcs/XXX-feature-name.md`
- Template: Abstract, Motivation, Detailed Design, Edge Cases, Metrics to Monitor.

**Mermaid flowchart — Synchronous payment flow**
```mermaid
    flowchart LR
        Client --> Monolith[Monolith API]
        Monolith --> Idem[Idempotency check]
        Idem --> DB[(PostgreSQL)]
        Idem --> Validate[Validation + Balance checks]
        Validate --> Ledger[Double-entry ledger]
        Ledger --> Txn[Finalize transaction]
        Txn --> Response[HTTP response]
        Ledger --> DB
        Txn --> DB
```

### 3. Hydra Pay Distributed
**Primary docs**: `hydra-pay-distributed/README.md`, `hydra-pay-distributed/HYDRA-PAY-DISTRIBUTED.md`, `hydra-pay-distributed/HYDRA-PAY-DISTRIBUTED-RUNBOOK.md`

**ADRs**
- When a design choice changes, create: `hydra-pay-distributed/docs/adrs/ADR-XXX-short-title.md`
- Template: Title, Status (Proposed/Accepted/Superseded), Context, Decision, Rationale, Consequences.

**RFCs**
- Before complex mechanisms, create: `hydra-pay-distributed/docs/rfcs/XXX-feature-name.md`
- Template: Abstract, Motivation, Detailed Design, Edge Cases, Metrics to Monitor.

**Mermaid flowchart — Asynchronous settlement with queue + cache**
```mermaid
flowchart LR
        Client --> Gateway[Gateway API]
        Gateway --> Idem[Idempotency check]
        Idem --> Cache[(Redis cache)]
        Gateway -->|PaymentCommand| MQ[(RabbitMQ)]
        MQ --> Ledger[Ledger worker]
        Ledger --> SQL[(PostgreSQL)]
        Ledger -->|PaymentNotification| MQ
        MQ --> Notify[Notification worker]
        Notify --> Dispatch[Dispatch / Log]
```

### 4. Load Tests (k6) + TCC Metrics
**Primary location**: `loadtests/`
- When k6 results are provided, update the TCC Results Table in Markdown format.
- Mandatory columns: Concurrent Users (100 / 500 / 1,000 VUs), Throughput (TPS), p95 Latency (ms), Error Rate (%).

## Ubiquitous Language
Ensure all documentation uses the banking terms: `Ledger`, `Entry`, `Idempotency`, `Settlement`.
