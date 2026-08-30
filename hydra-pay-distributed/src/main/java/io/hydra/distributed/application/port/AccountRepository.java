package io.hydra.distributed.application.port;

import io.hydra.distributed.domain.Account;
import io.hydra.distributed.domain.AccountId;

import java.util.List;
import java.util.Optional;

public interface AccountRepository {
    Optional<Account> findById(AccountId id);

    /**
     * Locks the account row (PESSIMISTIC_WRITE) for the duration of the current transaction.
     */
    Optional<Account> findByIdForUpdate(AccountId id);

    void saveAll(List<Account> accounts);
}
