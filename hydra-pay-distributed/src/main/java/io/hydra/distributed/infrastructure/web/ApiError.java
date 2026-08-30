package io.hydra.distributed.infrastructure.web;

public record ApiError(
        String code,
        String message,
        String correlationId
) {
}
