# Hydra Pay Distributed

Hydra Pay Distributed is the asynchronous implementation of the payment engine POC. It splits responsibilities across roles so that request acceptance, settlement, and notification can scale independently.

## Architecture
**Roles**
1. **Gateway**: receives `POST /payment`, validates input, handles idempotency, generates the transaction id, and publishes a rich payment command.
2. **Ledger**: consumes payment commands, applies the double-entry ledger, and persists the transaction with its final status.
3. **Notification**: consumes settlement notifications and logs them (placeholder for downstream integrations).

**Core dependencies**
- PostgreSQL: authoritative data store for accounts, transactions, ledger entries, and idempotency records.
- RabbitMQ: durable command and notification queues.
- Redis: idempotency response cache for fast replays (optional, can be disabled).

## Core flow (happy path)
```
Client
  -> Gateway (HTTP /payment)
     -> Redis (idempotency decision)
     -> RabbitMQ (payment command)
        -> Ledger (consume command)
           -> PostgreSQL (transaction + ledger entries + account balances)
            -> RabbitMQ (notification)
               -> Notification (log)
```

## Data model
- **accounts**: account balances.
- **transactions**: transfer intent and status (COMPLETED, FAILED).
- **ledger_entries**: immutable debit/credit entries (double-entry).
- **idempotency_keys**: request hash + response snapshot + state.

## Idempotency
- Every request must include `Idempotency-Key`.
- The gateway hashes the request and:
  - **PROCEED**: creates a new idempotency record and continues.
  - **IN_PROGRESS**: rejects with conflict.
  - **REPLAY**: returns the stored response without reprocessing.
- Redis caches **completed/failed** idempotency responses for fast replays and is the source of truth for gateway idempotency decisions.

## Messaging
- **payment-commands**: gateway -> ledger.
- **payment-notifications**: ledger -> notification.
- Correlation ID is propagated via headers for tracing across roles.

## Error handling
- Validation and currency errors return 400/422 with structured error payloads.
- Idempotency conflicts return 409.
- Ledger failures mark the transaction as FAILED and emit notifications accordingly.

## Observability
- JSON structured logging (logstash encoder).
- Actuator endpoints: `/actuator/health`, `/actuator/metrics`, `/actuator/prometheus`.
