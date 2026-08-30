# ADR-003: Asynchronous Settlement Pipeline

## Status
Superseded by ADR-004

## Context
The distributed Hydra must accept requests immediately and settle them asynchronously.

## Decision
Persist a PENDING transaction in the API, enqueue a payment command in RabbitMQ, and let the ledger worker complete settlement and emit a notification event.

## Consequences
- The API responds with HTTP 202 and a transaction identifier.
- Settlement outcomes are processed by background workers.
