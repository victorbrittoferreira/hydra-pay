package io.hydra.distributed.application.usecase;

public interface AcceptPaymentUseCase {
    AcceptPaymentResult handle(AcceptPaymentCommand command);
}
