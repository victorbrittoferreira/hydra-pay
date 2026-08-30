package io.hydra.distributed.infrastructure.idempotency;

public record IdempotencyCacheEntry(String requestHash, int responseStatus, String responseBody) {
}
