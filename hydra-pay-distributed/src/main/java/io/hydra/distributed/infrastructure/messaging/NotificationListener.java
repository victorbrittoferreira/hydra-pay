package io.hydra.distributed.infrastructure.messaging;

import io.hydra.distributed.infrastructure.web.CorrelationIdFilter;
import org.slf4j.Logger;
import org.slf4j.LoggerFactory;
import org.slf4j.MDC;
import org.springframework.amqp.rabbit.annotation.RabbitListener;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.messaging.handler.annotation.Header;
import org.springframework.stereotype.Component;

@Component
@ConditionalOnProperty(name = "hydra.role", havingValue = "notification")
public class NotificationListener {
    private static final Logger logger = LoggerFactory.getLogger(NotificationListener.class);

    @RabbitListener(queues = "${hydra.queues.payment-notifications}")
    public void handle(PaymentNotification notification,
                       @Header(name = CorrelationIdFilter.HEADER, required = false) String correlationId) {
        if (correlationId != null) {
            MDC.put(CorrelationIdFilter.MDC_KEY, correlationId);
        }
        try {
            logger.info("Notification dispatched for transaction {} with status {}",
                    notification.transactionId(), notification.status());
        } finally {
            if (correlationId != null) {
                MDC.remove(CorrelationIdFilter.MDC_KEY);
            }
        }
    }
}
