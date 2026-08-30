package io.hydra.distributed.infrastructure.persistence;

public enum IdempotencyState {
    IN_PROGRESS,
    COMPLETED,
    FAILED
}
