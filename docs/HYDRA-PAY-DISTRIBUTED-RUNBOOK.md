# Hydra Pay Distributed - Runbook

This document focuses on running and operating the distributed service locally or in a basic environment.

## Quick start
```
docker compose up --build
```
This starts PostgreSQL, RabbitMQ, Redis, and three service roles: gateway, ledger, notification.

## Roles
- **gateway**: HTTP API on port 8081.
- **ledger**: background consumer, no public HTTP traffic.
- **notification**: background consumer, no public HTTP traffic.

## Configuration
| Variable | Purpose | Default |
| --- | --- | --- |
| `HYDRA_ROLE` | Service role (`gateway`, `ledger`, `notification`) | `gateway` |
| `HYDRA_DB_URL` | PostgreSQL JDBC URL | `jdbc:postgresql://localhost:5432/hydra_distributed` |
| `HYDRA_DB_USER` | DB user | `hydra` |
| `HYDRA_DB_PASSWORD` | DB password | `hydra` |
| `HYDRA_RABBIT_HOST` | RabbitMQ host | `localhost` |
| `HYDRA_RABBIT_PORT` | RabbitMQ port | `5672` |
| `HYDRA_RABBIT_USER` | RabbitMQ user | `guest` |
| `HYDRA_RABBIT_PASSWORD` | RabbitMQ password | `guest` |
| `REDIS_HOST` | Redis host | `localhost` |
| `REDIS_PORT` | Redis port | `6379` |
| `hydra.redis.cache-enabled` | Redis idempotency cache | `true` |
| `hydra.redis.idempotency-ttl` | Cache TTL (ISO-8601 duration) | `PT24H` |

## API
**Endpoint**: `POST /payment`  
**Header**: `Idempotency-Key` (required)

**Body**
```json
{
  "debitAccountId": "00000001-1111-1111-1111-111111111111",
  "creditAccountId": "00000002-1111-1111-1111-111111111111",
  "amount": 125.50,
  "currency": "BRL"
}
```

**Response**: `202 Accepted` with a transaction ID. Settlement completes asynchronously.

## Operational notes
- If Redis is unavailable, set `hydra.redis.cache-enabled=false` to disable idempotency caching (replays will always be treated as new).
- Gateway is the only HTTP-facing role; ledger and notification are background workers.
- All roles share the same database and queue names.

## Troubleshooting
- **409 conflicts**: idempotency key reused with different payload or in-progress request.
- **Missing/slow settlements**: check RabbitMQ queue depth and ledger logs.
- **No notifications**: check notification consumer logs and queue bindings.
