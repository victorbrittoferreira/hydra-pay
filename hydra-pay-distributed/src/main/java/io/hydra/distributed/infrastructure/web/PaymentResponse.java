package io.hydra.distributed.infrastructure.web;

import io.hydra.distributed.application.usecase.AcceptPaymentResult;

import java.util.UUID;

public record PaymentResponse(
        UUID transactionId,
        String status
) {
    public static PaymentResponse from(AcceptPaymentResult result) {
        return new PaymentResponse(result.transactionId(), result.status().name());
    }
}
