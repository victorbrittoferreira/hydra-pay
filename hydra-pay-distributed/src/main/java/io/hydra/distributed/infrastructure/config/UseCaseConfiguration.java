package io.hydra.distributed.infrastructure.config;

import io.hydra.distributed.application.port.AccountRepository;
import io.hydra.distributed.application.port.LedgerRepository;
import io.hydra.distributed.application.port.TransactionRepository;
import io.hydra.distributed.application.service.AcceptPaymentService;
import io.hydra.distributed.application.service.SettlePaymentService;
import io.hydra.distributed.application.usecase.AcceptPaymentResult;
import io.hydra.distributed.application.usecase.AcceptPaymentUseCase;
import io.hydra.distributed.application.usecase.SettlePaymentResult;
import io.hydra.distributed.application.usecase.SettlePaymentUseCase;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.transaction.support.TransactionTemplate;

@Configuration
public class UseCaseConfiguration {

    @Bean
    @ConditionalOnProperty(name = "hydra.role", havingValue = "gateway")
    public AcceptPaymentUseCase acceptPaymentUseCase(TransactionRepository transactionRepository) {
        AcceptPaymentService service = new AcceptPaymentService(transactionRepository);
        return command -> {
            AcceptPaymentResult result = service.handle(command);
            if (result == null) {
                throw new IllegalStateException("Accept payment returned null");
            }
            return result;
        };
    }

    @Bean
    @ConditionalOnProperty(name = "hydra.role", havingValue = "ledger")
    public SettlePaymentUseCase settlePaymentUseCase(
            TransactionTemplate transactionTemplate,
            AccountRepository accountRepository,
            TransactionRepository transactionRepository,
            LedgerRepository ledgerRepository
    ) {
        SettlePaymentService service = new SettlePaymentService(
                accountRepository,
                transactionRepository,
                ledgerRepository
        );
        return command -> transactionTemplate.execute(status -> {
            SettlePaymentResult result = service.handle(command);
            if (result == null) {
                throw new IllegalStateException("Settle payment returned null");
            }
            return result;
        });
    }
}
