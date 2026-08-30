package io.hydra.distributed.application.port;

import io.hydra.distributed.domain.Transaction;
import io.hydra.distributed.domain.TransactionStatus;

import java.time.Instant;
import java.util.Optional;
import java.util.UUID;

public interface TransactionRepository {
    void save(Transaction transaction);

    Optional<Transaction> findById(UUID id);

    void updateStatus(UUID id, TransactionStatus status, Instant updatedAt);
}
