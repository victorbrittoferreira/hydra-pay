# ADR-004: Message-First Gateway

## Status
Accepted

## Context
The gateway previously performed a dual write: it persisted a PENDING transaction and then enqueued a payment command. Under high load, this synchronous database write exhausted the HikariCP pool and reduced throughput.

## Decision
Adopt a message-first gateway. The gateway validates business rules in memory, generates the transaction UUID, and publishes a rich payment command to RabbitMQ. The ledger worker becomes the sole component that writes to PostgreSQL, performing an atomic transaction that inserts the transaction with its final status, updates account balances, and writes ledger entries.

## Consequences
- The gateway no longer accesses PostgreSQL and remains stateless with respect to relational storage.
- The payment command schema must include all data required for settlement (account IDs, amount, currency, idempotency key).
- Transaction persistence and ledger updates are centralized in the ledger worker and executed atomically.
