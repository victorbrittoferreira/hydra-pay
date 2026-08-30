package io.hydra.distributed.infrastructure.persistence;

import io.hydra.distributed.domain.Currency;
import io.hydra.distributed.domain.TransactionStatus;
import jakarta.persistence.Column;
import jakarta.persistence.Entity;
import jakarta.persistence.EnumType;
import jakarta.persistence.Enumerated;
import jakarta.persistence.Id;
import jakarta.persistence.Table;

import java.math.BigDecimal;
import java.time.Instant;
import java.util.UUID;

@Entity
@Table(name = "transactions")
public class TransactionEntity implements org.springframework.data.domain.Persistable<java.util.UUID> {

    // 23/08 (backlog 0-ZERO-J): evita o SELECT escondido do merge().
    //
    // MEDIDO: uma unica transacao consumia 8 buscas de indice em `accounts` e 6
    // em `transactions` -- contra as 2 esperadas do duplo SELECT ... FOR UPDATE.
    // Metade era o ORM redescobrindo o que a aplicacao ja sabe.
    //
    // CAUSA: o @Id e ATRIBUIDO (UUID gerado na aplicacao, nao pelo banco). Sem
    // Persistable, o Spring Data nao sabe se a entidade e nova, entao chama
    // merge() -- e merge() SEMPRE faz um SELECT antes para decidir entre INSERT
    // e UPDATE. Com isNew() explicito, o INSERT vai direto.
    //
    // `novo` e transiente e nao vai para o banco: comeca true no construtor da
    // aplicacao e vira false quando o JPA carrega a linha (@PostLoad/@PostPersist).
    @jakarta.persistence.Transient
    private boolean novo = true;

    // getId() ja existe abaixo e satisfaz Persistable<UUID>.

    @Override
    public boolean isNew() { return this.novo; }

    @jakarta.persistence.PostLoad
    @jakarta.persistence.PostPersist
    void marcarPersistido() { this.novo = false; }

    @Id
    private UUID id;

    @Column(name = "debit_account_id", nullable = false)
    private UUID debitAccountId;

    @Column(name = "credit_account_id", nullable = false)
    private UUID creditAccountId;

    @Column(nullable = false, precision = 19, scale = 2)
    private BigDecimal amount;

    @Enumerated(EnumType.STRING)
    @Column(nullable = false, length = 3)
    private Currency currency;

    @Enumerated(EnumType.STRING)
    @Column(nullable = false, length = 20)
    private TransactionStatus status;

    @Column(name = "idempotency_key", nullable = false, length = 80)
    private String idempotencyKey;

    @Column(name = "created_at", nullable = false)
    private Instant createdAt;

    @Column(name = "updated_at", nullable = false)
    private Instant updatedAt;

    protected TransactionEntity() {
    }

    public TransactionEntity(
            UUID id,
            UUID debitAccountId,
            UUID creditAccountId,
            BigDecimal amount,
            Currency currency,
            TransactionStatus status,
            String idempotencyKey,
            Instant createdAt,
            Instant updatedAt
    ) {
        this.id = id;
        this.debitAccountId = debitAccountId;
        this.creditAccountId = creditAccountId;
        this.amount = amount;
        this.currency = currency;
        this.status = status;
        this.idempotencyKey = idempotencyKey;
        this.createdAt = createdAt;
        this.updatedAt = updatedAt;
    }

    public UUID getId() {
        return id;
    }

    public UUID getDebitAccountId() {
        return debitAccountId;
    }

    public UUID getCreditAccountId() {
        return creditAccountId;
    }

    public BigDecimal getAmount() {
        return amount;
    }

    public Currency getCurrency() {
        return currency;
    }

    public TransactionStatus getStatus() {
        return status;
    }

    public void setStatus(TransactionStatus status) {
        this.status = status;
    }

    public String getIdempotencyKey() {
        return idempotencyKey;
    }

    public Instant getCreatedAt() {
        return createdAt;
    }

    public Instant getUpdatedAt() {
        return updatedAt;
    }

    public void setUpdatedAt(Instant updatedAt) {
        this.updatedAt = updatedAt;
    }
}
