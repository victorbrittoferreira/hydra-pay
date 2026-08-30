package io.hydra.distributed.application.port;

import io.hydra.distributed.domain.LedgerEntry;

import java.util.List;

public interface LedgerRepository {
    void saveAll(List<LedgerEntry> entries);
}
