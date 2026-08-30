package io.hydra.distributed.infrastructure.persistence;

import io.hydra.distributed.application.port.TransactionRepository;
import io.hydra.distributed.domain.AccountId;
import io.hydra.distributed.domain.IdempotencyKey;
import io.hydra.distributed.domain.Money;
import io.hydra.distributed.domain.Transaction;
import io.hydra.distributed.domain.TransactionStatus;
import org.springframework.stereotype.Repository;

import java.time.Instant;
import java.util.Optional;
import java.util.UUID;

@Repository
public class JpaTransactionRepository implements TransactionRepository {
    private final TransactionJpaRepository transactionJpaRepository;

    public JpaTransactionRepository(TransactionJpaRepository transactionJpaRepository) {
        this.transactionJpaRepository = transactionJpaRepository;
    }

    @Override
    public void save(Transaction transaction) {
        TransactionEntity entity = new TransactionEntity(
                transaction.id(),
                transaction.debitAccountId().value(),
                transaction.creditAccountId().value(),
                transaction.amount().amount(),
                transaction.amount().currency(),
                transaction.status(),
                transaction.idempotencyKey().value(),
                transaction.createdAt(),
                transaction.updatedAt()
        );
        transactionJpaRepository.save(entity);
    }

    @Override
    public Optional<Transaction> findById(UUID id) {
        return transactionJpaRepository.findById(id)
                .map(entity -> new Transaction(
                        entity.getId(),
                        new AccountId(entity.getDebitAccountId()),
                        new AccountId(entity.getCreditAccountId()),
                        new Money(entity.getAmount(), entity.getCurrency()),
                        entity.getStatus(),
                        new IdempotencyKey(entity.getIdempotencyKey()),
                        entity.getCreatedAt(),
                        entity.getUpdatedAt()
                ));
    }

    @Override
    public void updateStatus(UUID id, TransactionStatus status, Instant updatedAt) {
        TransactionEntity entity = transactionJpaRepository.findById(id)
                .orElseThrow(() -> new IllegalStateException("Transaction not found: " + id));
        entity.setStatus(status);
        entity.setUpdatedAt(updatedAt);
        transactionJpaRepository.save(entity);
    }
}
