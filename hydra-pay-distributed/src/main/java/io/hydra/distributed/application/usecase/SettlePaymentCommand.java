package io.hydra.distributed.application.usecase;

import io.hydra.distributed.domain.AccountId;
import io.hydra.distributed.domain.IdempotencyKey;
import io.hydra.distributed.domain.Money;

import java.util.Objects;
import java.util.UUID;

public record SettlePaymentCommand(
        UUID transactionId,
        AccountId debitAccountId,
        AccountId creditAccountId,
        Money amount,
        IdempotencyKey idempotencyKey
) {
    public SettlePaymentCommand {
        Objects.requireNonNull(transactionId, "transactionId");
        Objects.requireNonNull(debitAccountId, "debitAccountId");
        Objects.requireNonNull(creditAccountId, "creditAccountId");
        Objects.requireNonNull(amount, "amount");
        Objects.requireNonNull(idempotencyKey, "idempotencyKey");
    }
}
