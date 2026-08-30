package io.hydra.distributed.infrastructure.idempotency;

import io.hydra.distributed.domain.IdempotencyKey;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.stereotype.Component;

import java.util.Optional;

@Component
@ConditionalOnProperty(name = "hydra.redis.cache-enabled", havingValue = "false", matchIfMissing = true)
public class NoopIdempotencyCache implements IdempotencyCache {
    @Override
    public Optional<IdempotencyCacheEntry> get(IdempotencyKey key) {
        return Optional.empty();
    }

    @Override
    public void put(IdempotencyKey key, String requestHash, int responseStatus, String responseBody) {
    }

    @Override
    public boolean putIfAbsent(IdempotencyKey key, String requestHash, int responseStatus, String responseBody) {
        return true;
    }
}
