package io.hydra.distributed.infrastructure.messaging;

import io.hydra.distributed.infrastructure.web.CorrelationIdFilter;
import org.slf4j.MDC;
import org.springframework.amqp.rabbit.connection.CorrelationData;
import org.springframework.amqp.rabbit.core.RabbitTemplate;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.stereotype.Component;

import java.time.Duration;
import java.util.concurrent.ExecutionException;
import java.util.concurrent.TimeoutException;

@Component
@ConditionalOnProperty(name = "hydra.role", havingValue = "gateway")
public class PaymentCommandPublisher {
    private final RabbitTemplate rabbitTemplate;
    private final String commandQueue;
    private final Duration confirmTimeout;

    public PaymentCommandPublisher(
            RabbitTemplate rabbitTemplate,
            @Value("${hydra.queues.payment-commands}") String commandQueue,
            @Value("${hydra.rabbit.publisher-confirm-timeout:PT5S}") Duration confirmTimeout
    ) {
        this.rabbitTemplate = rabbitTemplate;
        this.commandQueue = commandQueue;
        this.confirmTimeout = confirmTimeout;
    }

    public void publish(PaymentCommand command) {
        String correlationId = MDC.get(CorrelationIdFilter.MDC_KEY);
        CorrelationData correlationData = new CorrelationData(command.transactionId().toString());
        rabbitTemplate.convertAndSend(commandQueue, command, message -> {
            if (correlationId != null) {
                message.getMessageProperties().setHeader(CorrelationIdFilter.HEADER, correlationId);
            }
            return message;
        }, correlationData);
        awaitConfirm(correlationData);
    }

    private void awaitConfirm(CorrelationData correlationData) {
        try {
            CorrelationData.Confirm confirm = correlationData.getFuture()
                    .get(confirmTimeout.toMillis(), java.util.concurrent.TimeUnit.MILLISECONDS);
            if (!confirm.isAck()) {
                // nack do broker. Com overflow reject-publish na fila de comandos,
                // a causa dominante e backlog cheio — sobrecarga, nao erro do
                // cliente. O controller traduz em 503.
                throw new PaymentBacklogFullException(
                        "Payment command not acknowledged: " + confirm.getReason());
            }
        } catch (InterruptedException ex) {
            Thread.currentThread().interrupt();
            throw new IllegalStateException("Publisher confirm interrupted", ex);
        } catch (ExecutionException | TimeoutException ex) {
            throw new IllegalStateException("Publisher confirm failed", ex);
        }
    }
}
