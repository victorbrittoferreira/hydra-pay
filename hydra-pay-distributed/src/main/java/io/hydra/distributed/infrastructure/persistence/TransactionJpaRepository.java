package io.hydra.distributed.infrastructure.persistence;

import org.springframework.data.jpa.repository.JpaRepository;

import java.util.Optional;
import java.util.UUID;

public interface TransactionJpaRepository extends JpaRepository<TransactionEntity, UUID> {

    // 23/08 (ACHADOS A24): fallback de idempotencia quando o Redis erra.
    //
    // Usa o indice idx_transactions_idempotency_key, que JA EXISTIA -- 67 MB
    // com UMA varredura em 900 mil transacoes, vestigio da dupla escrita
    // removida. Agora ele serve para alguma coisa, sem custo de armazenamento.
    Optional<TransactionEntity> findByIdempotencyKey(String idempotencyKey);
}
