package io.hydra.distributed.application.usecase;

public interface SettlePaymentUseCase {
    SettlePaymentResult handle(SettlePaymentCommand command);
}
