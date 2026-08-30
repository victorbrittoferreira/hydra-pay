# Hydra Pay Distributed

Hydra Pay Distributed is the asynchronous implementation of the payment engine POC. The gateway accepts `POST /payment` requests, validates in memory, generates the transaction id, and enqueues a rich payment command for the ledger worker. The ledger finalizes settlement and emits a notification event.

## Distributed Architecture
This project is a single codebase running in three roles, selected by `HYDRA_ROLE`:

**Roles**
- **gateway**: REST API. Validates input, enforces idempotency, generates the transaction id, and publishes a `PaymentCommand` to RabbitMQ.
- **ledger**: Worker. Consumes `payment-commands`, settles the transfer, persists the transaction with its final status plus ledger entries, and publishes a `PaymentNotification`.
- **notification**: Consumer. Listens to `payment-notifications` and dispatches/logs the final status.

**Infrastructure**
- **PostgreSQL**: Source of truth (accounts, transactions, ledger, idempotency).
- **RabbitMQ**: Asynchronous communication between roles.
- **Redis (optional)**: Idempotency replay cache (enabled via `HYDRA_REDIS_CACHE_ENABLED`).

**End-to-end flow**
1. Client → **gateway** `POST /payment` with `Idempotency-Key`.
2. Gateway publishes a rich `PaymentCommand`.
3. **ledger** consumes the command, persists the transaction with its final status, settles, and publishes `PaymentNotification`.
4. **notification** consumes the event and logs/dispatches the outcome.

## Endpoint
`POST /payment`

**Header**
- `Idempotency-Key`: unique key per request

**Body**
```json
{
  "debitAccountId": "00000001-1111-1111-1111-111111111111",
  "creditAccountId": "00000002-1111-1111-1111-111111111111",
  "amount": 125.50,
  "currency": "BRL"
}
```

The gateway responds with HTTP 202 and the transaction identifier.

## Running Locally
Use the provided docker-compose to start RabbitMQ, PostgreSQL, Redis (idempotency response cache), and the three roles:
```
docker compose up --build
```

Gateway defaults:
```
HYDRA_DB_URL=jdbc:postgresql://localhost:5432/hydra_distributed
HYDRA_DB_USER=hydra
HYDRA_DB_PASSWORD=hydra
HYDRA_REDIS_CACHE_ENABLED=true
REDIS_HOST=localhost
REDIS_PORT=6379
```

Disable cache with:
```
HYDRA_REDIS_CACHE_ENABLED=false docker compose up --build
```
