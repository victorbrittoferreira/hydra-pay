package io.hydra.distributed.application.usecase;

import io.hydra.distributed.domain.TransactionStatus;

import java.util.UUID;

public record SettlePaymentResult(UUID transactionId, TransactionStatus status) {
}
