package io.hydra.distributed.infrastructure.web;

import com.fasterxml.jackson.core.JsonProcessingException;
import com.fasterxml.jackson.databind.ObjectMapper;
import io.hydra.distributed.application.service.InvalidCurrencyException;
import io.hydra.distributed.application.service.InvalidTransferException;
import io.hydra.distributed.application.usecase.AcceptPaymentCommand;
import io.hydra.distributed.application.usecase.AcceptPaymentResult;
import io.hydra.distributed.application.usecase.AcceptPaymentUseCase;
import io.hydra.distributed.domain.AccountId;
import io.hydra.distributed.domain.Currency;
import io.hydra.distributed.domain.IdempotencyKey;
import io.hydra.distributed.domain.Money;
import io.hydra.distributed.domain.TransactionStatus;
import io.hydra.distributed.infrastructure.idempotency.IdempotencyConflictException;
import io.hydra.distributed.infrastructure.idempotency.IdempotencyDecision;
import io.hydra.distributed.infrastructure.idempotency.IdempotencyManager;
import io.hydra.distributed.infrastructure.messaging.PaymentBacklogFullException;
import io.hydra.distributed.infrastructure.messaging.PaymentCommand;
import io.hydra.distributed.infrastructure.messaging.PaymentCommandPublisher;
import io.hydra.distributed.infrastructure.persistence.TransactionJpaRepository;
import jakarta.validation.Valid;
import org.slf4j.MDC;
import org.springframework.boot.autoconfigure.condition.ConditionalOnProperty;
import org.springframework.dao.DataIntegrityViolationException;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.http.ResponseEntity;
import org.springframework.web.bind.annotation.PostMapping;
import org.springframework.web.bind.annotation.RequestBody;
import org.springframework.web.bind.annotation.RequestHeader;
import org.springframework.web.bind.annotation.RestController;

import java.util.Locale;
import org.springframework.web.bind.annotation.GetMapping;
import org.springframework.web.bind.annotation.RequestParam;


@RestController
@ConditionalOnProperty(name = "hydra.role", havingValue = "gateway")
public class PaymentController {
    private final AcceptPaymentUseCase acceptPaymentUseCase;
    private final IdempotencyManager idempotencyManager;
    private final RequestHasher requestHasher;
    private final PaymentCommandPublisher paymentCommandPublisher;
    private final ObjectMapper objectMapper;
    // 23/08: usado SO no tratamento de duplicata (UNIQUE violado), nao no
    // caminho feliz. Ver replayDeDuplicata().
    private final TransactionJpaRepository transactionRepository;

    public PaymentController(
            AcceptPaymentUseCase acceptPaymentUseCase,
            IdempotencyManager idempotencyManager,
            RequestHasher requestHasher,
            PaymentCommandPublisher paymentCommandPublisher,
            ObjectMapper objectMapper,
            TransactionJpaRepository transactionRepository
    ) {
        this.transactionRepository = transactionRepository;
        this.acceptPaymentUseCase = acceptPaymentUseCase;
        this.idempotencyManager = idempotencyManager;
        this.requestHasher = requestHasher;
        this.paymentCommandPublisher = paymentCommandPublisher;
        this.objectMapper = objectMapper;
    }

    @PostMapping("/payment")
    public ResponseEntity<?> acceptPayment(
            @RequestHeader("Idempotency-Key") String idempotencyKey,
            @Valid @RequestBody PaymentRequest request
    ) {
        IdempotencyKey key;
        try {
            key = new IdempotencyKey(idempotencyKey);
        } catch (IllegalArgumentException ex) {
            return ResponseEntity.status(HttpStatus.BAD_REQUEST)
                    .body(error("INVALID_IDEMPOTENCY_KEY", ex.getMessage()));
        }
        String requestHash = requestHasher.hash(request);
        IdempotencyDecision decision;
        try {
            decision = idempotencyManager.evaluate(key, requestHash);
        } catch (IdempotencyConflictException ex) {
            return ResponseEntity.status(HttpStatus.CONFLICT)
                    .body(error("IDEMPOTENCY_CONFLICT", ex.getMessage()));
        }

        if (decision.state() == IdempotencyDecision.State.REPLAY) {
            return ResponseEntity.status(decision.responseStatus())
                    .contentType(MediaType.APPLICATION_JSON)
                    .body(decision.responseBody());
        }
        if (decision.state() == IdempotencyDecision.State.IN_PROGRESS) {
            return ResponseEntity.status(HttpStatus.CONFLICT)
                    .body(error("IDEMPOTENCY_IN_PROGRESS", "Idempotency key is being processed"));
        }

        try {
            Currency currency = resolveCurrency(request.currency());
            AcceptPaymentCommand command = new AcceptPaymentCommand(
                    new AccountId(request.debitAccountId()),
                    new AccountId(request.creditAccountId()),
                    new Money(request.amount(), currency),
                    currency,
                    key
            );
            AcceptPaymentResult result = acceptPaymentUseCase.handle(command);
            Money normalizedAmount = command.amount().normalized();
            PaymentCommand paymentCommand = new PaymentCommand(
                    result.transactionId(),
                    command.debitAccountId().value(),
                    command.creditAccountId().value(),
                    normalizedAmount.amount(),
                    normalizedAmount.currency(),
                    command.idempotencyKey().value()
            );
            paymentCommandPublisher.publish(paymentCommand);

            PaymentResponse response = PaymentResponse.from(result);
            idempotencyManager.complete(key, requestHash, HttpStatus.ACCEPTED.value(), serialize(response));
            return ResponseEntity.status(HttpStatus.ACCEPTED).body(response);
        } catch (DataIntegrityViolationException ex) {
            // 23/08: o UNIQUE em transactions.idempotency_key recusou o INSERT
            // do gateway. Significa que ESTA CHAVE JA FOI ACEITA antes -- e um
            // reenvio cuja entrada no Redis foi despejada (ver A24).
            //
            // Esta e a rede de seguranca que substituiu a consulta preventiva.
            // Ela custa uma consulta APENAS aqui, na duplicata real (~2% das
            // requisicoes), em vez de uma consulta em todas elas (~17% de vazao).
            // O proprio INSERT ja verificava o indice; so aproveitamos o aviso.
            //
            // O dinheiro NAO se move duas vezes: o INSERT falhou, nada foi
            // publicado na fila, e a transacao original segue intacta.
            return replayDeDuplicata(key, requestHash);
        } catch (PaymentBacklogFullException ex) {
            // 23/08 (corrige A31): a linha PENDING ja foi gravada pelo gateway
            // antes de publicar. Se a publicacao e recusada, sem isto ela ficava
            // ORFA em PENDING para sempre -- 9.077 num unico run, invisiveis
            // para o gate contabil porque nenhum dinheiro se moveu.
            // Marcar em vez de apagar: apagar esconderia que houve tentativa.
            marcarRejeitadaPorPublicacao(key);
            // Fila de comandos cheia (x-max-length + reject-publish). Sobrecarga,
            // nao erro do cliente: 503 e retentavel. Passa pelo fail() para a
            // chave de idempotencia nao ficar presa em IN_PROGRESS.
            return fail(key, requestHash, HttpStatus.SERVICE_UNAVAILABLE, "BACKLOG_FULL", ex.getMessage());
        } catch (InvalidCurrencyException ex) {
            return fail(key, requestHash, HttpStatus.UNPROCESSABLE_ENTITY, "INVALID_CURRENCY", ex.getMessage());
        } catch (InvalidTransferException ex) {
            return fail(key, requestHash, HttpStatus.BAD_REQUEST, "INVALID_TRANSFER", ex.getMessage());
        } catch (IllegalArgumentException ex) {
            return fail(key, requestHash, HttpStatus.BAD_REQUEST, "INVALID_REQUEST", ex.getMessage());
        }
    }

    private ResponseEntity<ApiError> fail(IdempotencyKey key, String requestHash, HttpStatus status, String code, String message) {
        ApiError error = error(code, message);
        idempotencyManager.fail(key, requestHash, status.value(), serialize(error));
        return ResponseEntity.status(status).body(error);
    }

    private ApiError error(String code, String message) {
        return new ApiError(code, message, MDC.get(CorrelationIdFilter.MDC_KEY));
    }

    /**
     * Reenvio detectado pelo UNIQUE: devolve a transacao original em vez de
     * criar outra. Repopula o Redis para que os proximos reenvios da mesma
     * chave sejam atendidos pelo cache, sem tocar no banco -- a duplicata custa
     * uma consulta na PRIMEIRA vez, nao em todas.
     */
    private ResponseEntity<Object> replayDeDuplicata(IdempotencyKey key, String requestHash) {
        return transactionRepository.findByIdempotencyKey(key.value())
                .map(t -> {
                    PaymentResponse resposta = new PaymentResponse(t.getId(), t.getStatus().name());
                    String corpo = serialize(resposta);
                    idempotencyManager.complete(key, requestHash, HttpStatus.ACCEPTED.value(), corpo);
                    return ResponseEntity.status(HttpStatus.ACCEPTED)
                            .contentType(MediaType.APPLICATION_JSON)
                            .body((Object) resposta);
                })
                .orElseGet(() -> ResponseEntity.status(HttpStatus.CONFLICT)
                        .body((Object) error("IDEMPOTENCY_CONFLICT",
                                "Idempotency key already used with different payload")));
    }

    /** Corrige A31: linha PENDING orfa quando a publicacao e recusada. */
    private void marcarRejeitadaPorPublicacao(IdempotencyKey key) {
        transactionRepository.findByIdempotencyKey(key.value()).ifPresent(t -> {
            t.setStatus(TransactionStatus.REJECTED_PUBLISH);
            t.setUpdatedAt(java.time.Instant.now());
            transactionRepository.save(t);
        });
    }

    private String serialize(Object payload) {
        try {
            return objectMapper.writeValueAsString(payload);
        } catch (JsonProcessingException ex) {
            throw new IllegalStateException("Unable to serialize response", ex);
        }
    }

    private Currency resolveCurrency(String currency) {
        if (currency == null || currency.isBlank()) {
            return Currency.BRL;
        }
        try {
            return Currency.valueOf(currency.trim().toUpperCase(Locale.ROOT));
        } catch (IllegalArgumentException ex) {
            throw new InvalidCurrencyException(currency);
        }
    }

    //add a health check
    @GetMapping("/health")
    public String health(@RequestParam String param) {
        return new String("UP");
    }
    
}
