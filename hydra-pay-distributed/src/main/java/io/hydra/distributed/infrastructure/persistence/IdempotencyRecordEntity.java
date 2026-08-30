package io.hydra.distributed.infrastructure.persistence;

import jakarta.persistence.Column;
import jakarta.persistence.Entity;
import jakarta.persistence.EnumType;
import jakarta.persistence.Enumerated;
import jakarta.persistence.Id;
import jakarta.persistence.Table;

import java.time.Instant;
import java.util.UUID;

@Entity
@Table(name = "idempotency_keys")
public class IdempotencyRecordEntity implements org.springframework.data.domain.Persistable<java.util.UUID> {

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

    @Column(name = "idempotency_key", nullable = false, length = 80, unique = true)
    private String idempotencyKey;

    @Column(name = "request_hash", nullable = false, length = 128)
    private String requestHash;

    @Column(name = "response_status")
    private Integer responseStatus;

    @Column(name = "response_body")
    private String responseBody;

    @Enumerated(EnumType.STRING)
    @Column(name = "state", nullable = false, length = 20)
    private IdempotencyState state;

    @Column(name = "created_at", nullable = false)
    private Instant createdAt;

    @Column(name = "updated_at", nullable = false)
    private Instant updatedAt;

    protected IdempotencyRecordEntity() {
    }

    public IdempotencyRecordEntity(
            UUID id,
            String idempotencyKey,
            String requestHash,
            IdempotencyState state,
            Instant createdAt,
            Instant updatedAt
    ) {
        this.id = id;
        this.idempotencyKey = idempotencyKey;
        this.requestHash = requestHash;
        this.state = state;
        this.createdAt = createdAt;
        this.updatedAt = updatedAt;
    }

    public UUID getId() {
        return id;
    }

    public String getIdempotencyKey() {
        return idempotencyKey;
    }

    public String getRequestHash() {
        return requestHash;
    }

    public Integer getResponseStatus() {
        return responseStatus;
    }

    public void setResponseStatus(Integer responseStatus) {
        this.responseStatus = responseStatus;
    }

    public String getResponseBody() {
        return responseBody;
    }

    public void setResponseBody(String responseBody) {
        this.responseBody = responseBody;
    }

    public IdempotencyState getState() {
        return state;
    }

    public void setState(IdempotencyState state) {
        this.state = state;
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
