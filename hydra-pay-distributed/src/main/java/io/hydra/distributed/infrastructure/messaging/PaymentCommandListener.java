package io.hydra.distributed.infrastructure.messaging;

import io.hydra.distributed.application.usecase.SettlePaymentCommand;
import io.hydra.distributed.application.usecase.SettlePaymentResult;
import io.hydra.distributed.application.usecase.SettlePaymentUseCase;
import io.hydra.distributed.domain.AccountId;
import io.hydra.distributed.domain.IdempotencyKey;
import io.hydra.distributed.domain.Money;
import io.hydra.distributed.infrastructure.web.CorrelationIdFilter;
import org.slf4j.MDC;
import org.springframework.amqp.rabbit.annotation.RabbitListener;
import org.springframework.amqp.rabbit.core.RabbitTemplate;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.messaging.handler.annotation.Header;
import org.springframework.stereotype.Component;

@Component
@ConditionalOnProperty(name = "hydra.role", havingValue = "ledger")
public class PaymentCommandListener {
    private final SettlePaymentUseCase settlePaymentUseCase;
    private final RabbitTemplate rabbitTemplate;
    private final String notificationQueue;

    public PaymentCommandListener(
            SettlePaymentUseCase settlePaymentUseCase,
            RabbitTemplate rabbitTemplate,
            @Value("${hydra.queues.payment-notifications}") String notificationQueue
    ) {
        this.settlePaymentUseCase = settlePaymentUseCase;
        this.rabbitTemplate = rabbitTemplate;
        this.notificationQueue = notificationQueue;
    }

    @RabbitListener(queues = "${hydra.queues.payment-commands}")
    public void handle(PaymentCommand command,
                       @Header(name = CorrelationIdFilter.HEADER, required = false) String correlationId) {
        if (correlationId != null) {
            MDC.put(CorrelationIdFilter.MDC_KEY, correlationId);
        }
        try {
            SettlePaymentCommand settleCommand = new SettlePaymentCommand(
                    command.transactionId(),
                    new AccountId(command.debitAccountId()),
                    new AccountId(command.creditAccountId()),
                    new Money(command.amount(), command.currency()),
                    new IdempotencyKey(command.idempotencyKey())
            );
            SettlePaymentResult result = settlePaymentUseCase.handle(settleCommand);
            PaymentNotification notification = new PaymentNotification(
                    result.transactionId().toString(),
                    result.status().name()
            );
            rabbitTemplate.convertAndSend(notificationQueue, notification, message -> {
                if (correlationId != null) {
                    message.getMessageProperties().setHeader(CorrelationIdFilter.HEADER, correlationId);
                }
                return message;
            });
        } finally {
            if (correlationId != null) {
                MDC.remove(CorrelationIdFilter.MDC_KEY);
            }
        }
    }
}
