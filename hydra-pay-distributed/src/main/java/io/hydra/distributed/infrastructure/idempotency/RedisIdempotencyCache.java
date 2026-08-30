package io.hydra.distributed.infrastructure.idempotency;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.ObjectMapper;
import io.hydra.distributed.domain.IdempotencyKey;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.data.redis.core.StringRedisTemplate;
import org.springframework.stereotype.Component;

import java.time.Duration;
import java.util.Optional;

@Component
@ConditionalOnProperty(name = "hydra.redis.cache-enabled", havingValue = "true")
public class RedisIdempotencyCache implements IdempotencyCache {
    private final StringRedisTemplate redisTemplate;
    private final ObjectMapper objectMapper;
    private final Duration ttl;
    private final String keyPrefix;

    public RedisIdempotencyCache(
            StringRedisTemplate redisTemplate,
            ObjectMapper objectMapper,
            @Value("${hydra.redis.idempotency-ttl:PT24H}") Duration ttl,
            @Value("${hydra.redis.key-prefix:hydra:idempotency:}") String keyPrefix
    ) {
        this.redisTemplate = redisTemplate;
        this.objectMapper = objectMapper;
        this.ttl = ttl;
        this.keyPrefix = keyPrefix;
    }

    @Override
    public Optional<IdempotencyCacheEntry> get(IdempotencyKey key) {
        String payload = redisTemplate.opsForValue().get(cacheKey(key));
        if (payload == null) {
            return Optional.empty();
        }
        try {
            return Optional.of(objectMapper.readValue(payload, IdempotencyCacheEntry.class));
        } catch (JsonProcessingException ex) {
            throw new IllegalStateException("Unable to deserialize idempotency cache entry", ex);
        }
    }

    @Override
    public void put(IdempotencyKey key, String requestHash, int responseStatus, String responseBody) {
        IdempotencyCacheEntry entry = new IdempotencyCacheEntry(requestHash, responseStatus, responseBody);
        try {
            String payload = objectMapper.writeValueAsString(entry);
            redisTemplate.opsForValue().set(cacheKey(key), payload, ttl);
        } catch (JsonProcessingException ex) {
            throw new IllegalStateException("Unable to serialize idempotency cache entry", ex);
        }
    }

    @Override
    public boolean putIfAbsent(IdempotencyKey key, String requestHash, int responseStatus, String responseBody) {
        IdempotencyCacheEntry entry = new IdempotencyCacheEntry(requestHash, responseStatus, responseBody);
        try {
            String payload = objectMapper.writeValueAsString(entry);
            Boolean claimed = redisTemplate.opsForValue().setIfAbsent(cacheKey(key), payload, ttl);
            return Boolean.TRUE.equals(claimed);
        } catch (JsonProcessingException ex) {
            throw new IllegalStateException("Unable to serialize idempotency cache entry", ex);
        }
    }

    private String cacheKey(IdempotencyKey key) {
        return keyPrefix + key.value();
    }
}
