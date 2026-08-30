package io.hydra.distributed.application.usecase;

import io.hydra.distributed.domain.TransactionStatus;

import java.util.UUID;

public record AcceptPaymentResult(UUID transactionId, TransactionStatus status) {
}
