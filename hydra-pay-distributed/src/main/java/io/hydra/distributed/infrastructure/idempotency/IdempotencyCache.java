package io.hydra.distributed.infrastructure.idempotency;

import io.hydra.distributed.domain.IdempotencyKey;

import java.util.Optional;

public interface IdempotencyCache {
    Optional<IdempotencyCacheEntry> get(IdempotencyKey key);

    void put(IdempotencyKey key, String requestHash, int responseStatus, String responseBody);

    /**
     * Claims the key atomically. Returns false if another request already holds it.
     */
    boolean putIfAbsent(IdempotencyKey key, String requestHash, int responseStatus, String responseBody);
}
