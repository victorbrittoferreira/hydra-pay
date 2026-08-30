package io.hydra.distributed.application.service;

import io.hydra.distributed.application.port.AccountRepository;
import io.hydra.distributed.application.port.LedgerRepository;
import io.hydra.distributed.application.port.TransactionRepository;
import io.hydra.distributed.application.usecase.SettlePaymentCommand;
import io.hydra.distributed.application.usecase.SettlePaymentResult;
import io.hydra.distributed.application.usecase.SettlePaymentUseCase;
import io.hydra.distributed.domain.Account;
import io.hydra.distributed.domain.AccountId;
import io.hydra.distributed.domain.EntryType;
import io.hydra.distributed.domain.InsufficientFundsException;
import io.hydra.distributed.domain.LedgerEntry;
import io.hydra.distributed.domain.Money;
import io.hydra.distributed.domain.Transaction;
import io.hydra.distributed.domain.TransactionStatus;

import java.time.Instant;
import java.util.List;
import java.util.UUID;

public class SettlePaymentService implements SettlePaymentUseCase {
    private final AccountRepository accountRepository;
    private final TransactionRepository transactionRepository;
    private final LedgerRepository ledgerRepository;

    public SettlePaymentService(
            AccountRepository accountRepository,
            TransactionRepository transactionRepository,
            LedgerRepository ledgerRepository
    ) {
        this.accountRepository = accountRepository;
        this.transactionRepository = transactionRepository;
        this.ledgerRepository = ledgerRepository;
    }

    @Override
    public SettlePaymentResult handle(SettlePaymentCommand command) {
        // Guarda de reentrega: o broker pode entregar a mesma mensagem duas vezes.
        //
        // 23/08 -- ATENCAO, esta condicao mudou. Antes bastava a linha EXISTIR,
        // porque so o ledger a criava. Agora o GATEWAY grava a transacao como
        // PENDING antes de publicar (ver AcceptPaymentService), entao a linha
        // existe sempre e a guarda antiga fazia o ledger desistir de TUDO --
        // zero liquidacao, zero partida, todas as transacoes presas em PENDING.
        // O criterio correto e o STATUS: so ja foi processada se saiu de PENDING.
        Transaction existing = transactionRepository.findById(command.transactionId()).orElse(null);
        if (existing != null && existing.status() != TransactionStatus.PENDING) {
            return new SettlePaymentResult(existing.id(), existing.status());
        }
        Money amount = command.amount().normalized();
        try {
            // Trava sempre na mesma ordem global (menor UUID primeiro) para evitar deadlock sob carga
            // concorrente entre transferências que envolvem as mesmas duas contas em sentidos opostos.
            AccountId debitId = command.debitAccountId();
            AccountId creditId = command.creditAccountId();
            AccountId firstId = debitId.value().compareTo(creditId.value()) < 0 ? debitId : creditId;
            AccountId secondId = firstId.equals(debitId) ? creditId : debitId;

            Account firstLocked = accountRepository.findByIdForUpdate(firstId)
                    .orElseThrow(() -> new AccountNotFoundException(firstId.value()));
            Account secondLocked = accountRepository.findByIdForUpdate(secondId)
                    .orElseThrow(() -> new AccountNotFoundException(secondId.value()));

            Account debitAccount = firstId.equals(debitId) ? firstLocked : secondLocked;
            Account creditAccount = firstId.equals(debitId) ? secondLocked : firstLocked;

            Account updatedDebit = debitAccount.debit(amount);
            Account updatedCredit = creditAccount.credit(amount);

            Instant now = Instant.now();
            // 23/08: ATUALIZA em vez de recriar. O gateway ja gravou a linha
            // como PENDING com o created_at da ACEITACAO -- recria-la aqui
            // sobrescreveria esse carimbo e destruiria a medicao de latencia
            // ponta a ponta (created_at = aceite, updated_at = liquidacao).
            // O fallback cobre o caso de a linha nao existir (gateway antigo ou
            // falha na gravacao): grava do zero, com os dois carimbos iguais.
            atualizarOuCriar(command, amount, TransactionStatus.COMPLETED, now);
            LedgerEntry debitEntry = new LedgerEntry(
                    UUID.randomUUID(),
                    command.transactionId(),
                    command.debitAccountId(),
                    EntryType.DEBIT,
                    amount,
                    now
            );
            LedgerEntry creditEntry = new LedgerEntry(
                    UUID.randomUUID(),
                    command.transactionId(),
                    command.creditAccountId(),
                    EntryType.CREDIT,
                    amount,
                    now
            );

            ledgerRepository.saveAll(List.of(debitEntry, creditEntry));
            accountRepository.saveAll(List.of(updatedDebit, updatedCredit));
            return new SettlePaymentResult(command.transactionId(), TransactionStatus.COMPLETED);
        } catch (InsufficientFundsException | AccountNotFoundException ex) {
            Instant now = Instant.now();
            // 23/08: separa recusa de NEGOCIO (saldo) de outras falhas. Sem isso
            // a analise pos-run nao distinguia um pagamento negado por saldo de
            // um erro de dados -- motivos com significado oposto.
            TransactionStatus st = (ex instanceof InsufficientFundsException)
                    ? TransactionStatus.INSUFFICIENT_FUNDS
                    : TransactionStatus.FAILED;
            atualizarOuCriar(command, amount, st, now);
            return new SettlePaymentResult(command.transactionId(), st);
        }
    }
    /**
     * Preserva o created_at gravado pelo gateway (a ACEITACAO) e atualiza so o
     * status e o updated_at (a LIQUIDACAO). A diferenca entre os dois carimbos
     * e a latencia ponta a ponta -- ver AcceptPaymentService.
     * Se a linha nao existir, cria com os dois carimbos iguais.
     */
    private void atualizarOuCriar(SettlePaymentCommand command, Money amount,
                                  TransactionStatus status, Instant now) {
        try {
            transactionRepository.updateStatus(command.transactionId(), status, now);
        } catch (IllegalStateException naoEncontrada) {
            transactionRepository.save(new Transaction(
                    command.transactionId(),
                    command.debitAccountId(),
                    command.creditAccountId(),
                    amount,
                    status,
                    command.idempotencyKey(),
                    now,
                    now
            ));
        }
    }

}
