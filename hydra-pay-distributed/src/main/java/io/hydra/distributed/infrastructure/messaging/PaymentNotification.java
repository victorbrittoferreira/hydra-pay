package io.hydra.distributed.infrastructure.messaging;

public record PaymentNotification(
        String transactionId,
        String status
) {
}
