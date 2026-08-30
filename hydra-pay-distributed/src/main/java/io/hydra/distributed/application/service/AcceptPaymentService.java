package io.hydra.distributed.application.service;

import io.hydra.distributed.application.usecase.AcceptPaymentCommand;
import io.hydra.distributed.application.usecase.AcceptPaymentResult;
import io.hydra.distributed.application.usecase.AcceptPaymentUseCase;
import io.hydra.distributed.application.port.TransactionRepository;
import io.hydra.distributed.domain.Currency;
import io.hydra.distributed.domain.Transaction;
import io.hydra.distributed.domain.TransactionStatus;

import java.time.Instant;
import java.util.UUID;

public class AcceptPaymentService implements AcceptPaymentUseCase {

    // 23/08: o gateway passou a GRAVAR a transacao como PENDING antes de
    // publicar. Ate aqui ele so gerava um UUID e devolvia.
    //
    // MOTIVO 1 -- LACUNA METODOLOGICA (o principal). Os dois sistemas mediam
    // coisas diferentes: o monolito e cronometrado aceitando E liquidando (ele
    // devolve 200 apos o commit); o distribuido, so aceitando (202 e sai). Toda
    // comparacao de latencia ate 23/08 comparou "aceitar+liquidar" contra
    // "so aceitar" -- e o distribuido "ganhava" por estar sendo medido fazendo
    // menos trabalho. Com a linha criada aqui, `created_at` marca a aceitacao e
    // `updated_at` a liquidacao: a diferenca e a latencia PONTA A PONTA, medida
    // no servidor, sem uma requisicao a mais e sem tocar no gerador. No
    // monolito os dois carimbos coincidem, que e a resposta correta para um
    // sistema sincrono.
    //
    // MOTIVO 2 -- o 202 prometia um transactionId que NAO EXISTIA em lugar
    // nenhum ate o ledger processar (ver ACHADOS A27). Se o sistema caisse
    // entre o 202 e a liquidacao, o cliente ficava com um identificador de algo
    // que nunca existiu, sem como consulta-lo.
    //
    // MOTIVO 3 -- o fallback de idempotencia (A24) passa a encontrar a linha
    // mesmo antes da liquidacao, fechando a janela entre o 202 e o commit do
    // ledger.
    //
    // CUSTO ACEITO: uma escrita a mais no caminho critico, no servico que ja e
    // o mais pressionado. Precisa ser medido, nao assumido.
    private final TransactionRepository transactionRepository;

    public AcceptPaymentService(TransactionRepository transactionRepository) {
        this.transactionRepository = transactionRepository;
    }

    @Override
    public AcceptPaymentResult handle(AcceptPaymentCommand command) {
        validateCommand(command);
        UUID transactionId = UUID.randomUUID();

        Instant agora = Instant.now();
        transactionRepository.save(new Transaction(
                transactionId,
                command.debitAccountId(),
                command.creditAccountId(),
                command.amount(),
                TransactionStatus.PENDING,
                command.idempotencyKey(),
                agora,
                agora
        ));

        return new AcceptPaymentResult(transactionId, TransactionStatus.PENDING);
    }

    private void validateCommand(AcceptPaymentCommand command) {
        if (command.debitAccountId().equals(command.creditAccountId())) {
            throw new InvalidTransferException("Debit and credit accounts must differ");
        }
        if (command.amount().amount().signum() <= 0) {
            throw new InvalidTransferException("Amount must be positive");
        }
        if (command.currency() != Currency.BRL) {
            throw new InvalidCurrencyException(command.currency().name());
        }
        if (command.idempotencyKey().value().isBlank()) {
            throw new InvalidTransferException("Idempotency key is required");
        }
    }
}
