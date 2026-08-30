package io.hydra.distributed.application.usecase;

import io.hydra.distributed.domain.AccountId;
import io.hydra.distributed.domain.Currency;
import io.hydra.distributed.domain.IdempotencyKey;
import io.hydra.distributed.domain.Money;

import java.util.Objects;

public record AcceptPaymentCommand(
        AccountId debitAccountId,
        AccountId creditAccountId,
        Money amount,
        Currency currency,
        IdempotencyKey idempotencyKey
) {
    public AcceptPaymentCommand {
        Objects.requireNonNull(debitAccountId, "debitAccountId");
        Objects.requireNonNull(creditAccountId, "creditAccountId");
        Objects.requireNonNull(amount, "amount");
        Objects.requireNonNull(currency, "currency");
        Objects.requireNonNull(idempotencyKey, "idempotencyKey");
    }
}
