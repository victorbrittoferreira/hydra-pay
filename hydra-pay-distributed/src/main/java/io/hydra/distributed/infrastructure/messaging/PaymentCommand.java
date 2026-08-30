package io.hydra.distributed.infrastructure.messaging;

import io.hydra.distributed.domain.Currency;

import java.math.BigDecimal;
import java.util.UUID;

public record PaymentCommand(
        UUID transactionId,
        UUID debitAccountId,
        UUID creditAccountId,
        BigDecimal amount,
        Currency currency,
        String idempotencyKey
) {
}
