package io.hydra.distributed.infrastructure.persistence;

import io.hydra.distributed.domain.Currency;
import io.hydra.distributed.domain.EntryType;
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
@Table(name = "ledger_entries")
public class LedgerEntryEntity implements org.springframework.data.domain.Persistable<java.util.UUID> {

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

    @Column(name = "transaction_id", nullable = false)
    private UUID transactionId;

    @Column(name = "account_id", nullable = false)
    private UUID accountId;

    @Enumerated(EnumType.STRING)
    @Column(name = "entry_type", nullable = false, length = 10)
    private EntryType entryType;

    @Column(nullable = false, precision = 19, scale = 2)
    private BigDecimal amount;

    @Enumerated(EnumType.STRING)
    @Column(nullable = false, length = 3)
    private Currency currency;

    @Column(name = "created_at", nullable = false)
    private Instant createdAt;

    protected LedgerEntryEntity() {
    }

    public LedgerEntryEntity(
            UUID id,
            UUID transactionId,
            UUID accountId,
            EntryType entryType,
            BigDecimal amount,
            Currency currency,
            Instant createdAt
    ) {
        this.id = id;
        this.transactionId = transactionId;
        this.accountId = accountId;
        this.entryType = entryType;
        this.amount = amount;
        this.currency = currency;
        this.createdAt = createdAt;
    }

    public UUID getId() {
        return id;
    }

    public UUID getTransactionId() {
        return transactionId;
    }

    public UUID getAccountId() {
        return accountId;
    }

    public EntryType getEntryType() {
        return entryType;
    }

    public BigDecimal getAmount() {
        return amount;
    }

    public Currency getCurrency() {
        return currency;
    }

    public Instant getCreatedAt() {
        return createdAt;
    }
}
