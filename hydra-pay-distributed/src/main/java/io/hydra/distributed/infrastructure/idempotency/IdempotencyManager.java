package io.hydra.distributed.infrastructure.idempotency;

import io.hydra.distributed.domain.IdempotencyKey;
import io.hydra.distributed.infrastructure.idempotency.IdempotencyConflictException;
import io.hydra.distributed.infrastructure.idempotency.IdempotencyDecision;
import io.hydra.distributed.infrastructure.persistence.TransactionEntity;
import io.hydra.distributed.infrastructure.persistence.TransactionJpaRepository;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.http.HttpStatus;
import org.springframework.stereotype.Component;

import java.util.Optional;

@Component
public class IdempotencyManager {
    private final IdempotencyCache idempotencyCache;
    private final TransactionJpaRepository transactionRepository;
    private final boolean fallbackDb;

    public IdempotencyManager(
            IdempotencyCache idempotencyCache,
            TransactionJpaRepository transactionRepository,
            @Value("${hydra.redis.fallback-db:true}") boolean fallbackDb) {
        this.idempotencyCache = idempotencyCache;
        this.transactionRepository = transactionRepository;
        this.fallbackDb = fallbackDb;
    }

    public IdempotencyDecision evaluate(IdempotencyKey key, String requestHash) {
        Optional<IdempotencyCacheEntry> cached = idempotencyCache.get(key);
        
        if (cached.isPresent()) {
            IdempotencyCacheEntry entry = cached.get();
            
            // Valida se a chave pertence a uma requisição com o mesmo payload
            if (!entry.requestHash().equals(requestHash)) {
                throw new IdempotencyConflictException("Idempotency key conflict");
            }
            
            // Se o estado no Redis for o marcador de progresso, barra transações simultâneas
            if ("IN_PROGRESS".equals(entry.responseBody())) {
                return IdempotencyDecision.inProgress();
            }
            
            return IdempotencyDecision.replay(entry.responseStatus(), entry.responseBody());
        }

        // ====================================================================
        // CACHE MISS — 23/08: consulta preventiva DESLIGADA por padrao.
        // ====================================================================
        // POR QUE ELA EXISTIA: o Redis despeja ~650 mil chaves por run e um
        // reenvio apos o despejo virava pagamento NOVO -- 21.547 duplicatas e
        // R$ 4.909.730,87 movidos indevidamente (ACHADOS A24).
        //
        // POR QUE FOI DESLIGADA: custo medido de ~17% de vazao (789.249 sem ela
        // contra 656.844 com ela). E o custo e permanente, nao de partida: cada
        // pagamento novo traz chave nova que ninguem consultou, entao o miss e
        // ~100% por construcao e esta consulta roda em TODA requisicao para,
        // em ~98% dos casos, responder "nunca vi".
        //
        // O QUE A SUBSTITUI: o UNIQUE em transactions.idempotency_key mais o
        // gateway gravando a linha PENDING. A colisao passa a ser detectada
        // pelo proprio INSERT -- que ja aconteceria de qualquer forma -- e
        // tratada por excecao no PaymentController. Custo zero no caminho
        // feliz; so a duplicata real paga uma consulta.
        //
        // hydra.redis.fallback-db=true religa a consulta preventiva, para
        // comparar as duas estrategias sem recompilar.
        if (fallbackDb) {
            Optional<TransactionEntity> liquidada =
                    transactionRepository.findByIdempotencyKey(key.value());
            if (liquidada.isPresent()) {
                TransactionEntity t = liquidada.get();
                String corpo = "{\"transactionId\":\"" + t.getId()
                        + "\",\"status\":\"" + t.getStatus().name() + "\"}";
                return IdempotencyDecision.replay(HttpStatus.ACCEPTED.value(), corpo);
            }
        }

        // Reivindica atomicamente o estado transiente IN_PROGRESS no Redis.
        // setIfAbsent evita que duas requisições concorrentes com a mesma chave sejam ambas aceitas (T-04).
        boolean claimed = idempotencyCache.putIfAbsent(key, requestHash, HttpStatus.CONFLICT.value(), "IN_PROGRESS");
        if (!claimed) {
            // Outra requisição já reivindicou a chave entre o get() acima e esta chamada.
            return IdempotencyDecision.inProgress();
        }

        return IdempotencyDecision.proceed();
    }

    // 23/08: o requestHash passou a vir por PARAMETRO.
    //
    // ANTES, complete() e fail() faziam um get() no Redis so para recuperar o
    // requestHash -- um dado que o CHAMADOR ja tem: o PaymentController o
    // calcula (requestHasher.hash) e o passa para evaluate() tres linhas antes.
    // Era uma ida de rede para buscar algo que estava na pilha.
    //
    // CUSTO QUE ISSO TINHA: por requisicao nova o Redis atendia 4 operacoes
    // (GET miss no evaluate, SETNX, GET hit no complete, SET) onde 3 bastam.
    // 25% do trafego era esse get() de volta -- e era ele que produzia a razao
    // hits/misses travada em 50/50, que eu vinha lendo como "metade das
    // consultas encontra a chave". Nao era: era o gateway relendo o que acabara
    // de escrever. A idempotencia de verdade aparece em outcome_replay.
    //
    // POR QUE IMPORTA: o Redis e o unico container com estrangulamento de CPU
    // medido (424 periodos throttled de 9.065, ~40s de espera). Aumentar a cota
    // de 0,20 para 0,30 baixou a proporcao de 7,5% para 4,7% mas deixou a espera
    // absoluta igual -- o problema e rajada, nao media. Cortar 25% das operacoes
    // ataca a causa.
    public void complete(IdempotencyKey key, String requestHash, int status, String responseBody) {
        // Muda o estado de IN_PROGRESS para o payload real de sucesso (HTTP 202)
        idempotencyCache.put(key, requestHash, status, responseBody);
    }

    public void fail(IdempotencyKey key, String requestHash, int status, String responseBody) {
        // Falha de negocio ou validacao: grava o desfecho para que a retentativa
        // receba a mesma resposta em vez de reprocessar.
        idempotencyCache.put(key, requestHash, status, responseBody);
    }
}

// package io.hydra.distributed.infrastructure.idempotency;

// import io.hydra.distributed.domain.IdempotencyKey;
// import io.hydra.distributed.infrastructure.persistence.IdempotencyJpaRepository;
// import io.hydra.distributed.infrastructure.persistence.IdempotencyRecordEntity;
// import io.hydra.distributed.infrastructure.persistence.IdempotencyState;
// import org.springframework.dao.DataIntegrityViolationException;
// import org.springframework.stereotype.Component;

// import java.time.Instant;
// import java.util.Optional;
// import java.util.UUID;

// @Component
// public class IdempotencyManager {
//     private final IdempotencyJpaRepository idempotencyRepository;
//     private final IdempotencyCache idempotencyCache;

//     public IdempotencyManager(IdempotencyJpaRepository idempotencyRepository, IdempotencyCache idempotencyCache) {
//         this.idempotencyRepository = idempotencyRepository;
//         this.idempotencyCache = idempotencyCache;
//     }

//     public IdempotencyDecision evaluate(IdempotencyKey key, String requestHash) {
//         Optional<IdempotencyCacheEntry> cached = idempotencyCache.get(key);
//         if (cached.isPresent()) {
//             IdempotencyCacheEntry entry = cached.get();
//             if (!entry.requestHash().equals(requestHash)) {
//                 throw new IdempotencyConflictException("Idempotency key conflict");
//             }
//             return IdempotencyDecision.replay(entry.responseStatus(), entry.responseBody());
//         }
//         Optional<IdempotencyRecordEntity> existing = idempotencyRepository.findByIdempotencyKey(key.value());
//         if (existing.isPresent()) {
//             return resolveExisting(existing.get(), requestHash);
//         }

//         IdempotencyRecordEntity created = new IdempotencyRecordEntity(
//                 UUID.randomUUID(),
//                 key.value(),
//                 requestHash,
//                 IdempotencyState.IN_PROGRESS,
//                 Instant.now(),
//                 Instant.now()
//         );

//         try {
//             idempotencyRepository.save(created);
//             return IdempotencyDecision.proceed();
//         } catch (DataIntegrityViolationException ex) {
//             IdempotencyRecordEntity concurrent = idempotencyRepository.findByIdempotencyKey(key.value())
//                     .orElseThrow(() -> ex);
//             return resolveExisting(concurrent, requestHash);
//         }
//     }

//     public void complete(IdempotencyKey key, int status, String responseBody) {
//         updateRecord(key, status, responseBody, IdempotencyState.COMPLETED);
//     }

//     public void fail(IdempotencyKey key, int status, String responseBody) {
//         updateRecord(key, status, responseBody, IdempotencyState.FAILED);
//     }

//     private IdempotencyDecision resolveExisting(IdempotencyRecordEntity record, String requestHash) {
//         if (!record.getRequestHash().equals(requestHash)) {
//             throw new IdempotencyConflictException("Idempotency key conflict");
//         }
//         if (record.getState() == IdempotencyState.IN_PROGRESS) {
//             return IdempotencyDecision.inProgress();
//         }
//         return IdempotencyDecision.replay(record.getResponseStatus(), record.getResponseBody());
//     }

//     private void updateRecord(IdempotencyKey key, int status, String responseBody, IdempotencyState state) {
//         IdempotencyRecordEntity record = idempotencyRepository.findByIdempotencyKey(key.value())
//                 .orElseThrow(() -> new IdempotencyConflictException("Idempotency key not found"));
//         record.setResponseStatus(status);
//         record.setResponseBody(responseBody);
//         record.setState(state);
//         record.setUpdatedAt(Instant.now());
//         idempotencyRepository.save(record);
//         idempotencyCache.put(key, record.getRequestHash(), status, responseBody);
//     }
// }
