package io.hydra.distributed.infrastructure.messaging;

/**
 * O broker recusou o comando porque a fila atingiu x-max-length (overflow
 * reject-publish). E sinal de sobrecarga, nao de erro do cliente: a requisicao
 * era valida e pode ser repetida depois.
 *
 * <p>Existe separada de IllegalStateException porque o controller precisa
 * distinguir "backlog cheio" (503, retentavel) de falha generica de publicacao.
 */
public class PaymentBacklogFullException extends RuntimeException {

    public PaymentBacklogFullException(String message) {
        super(message);
    }
}
