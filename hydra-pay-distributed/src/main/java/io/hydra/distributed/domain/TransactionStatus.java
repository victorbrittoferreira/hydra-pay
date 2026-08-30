package io.hydra.distributed.domain;

public enum TransactionStatus {
    PENDING,
    COMPLETED,

    // 23/08: FAILED foi desdobrado. Antes um unico estado cobria motivos com
    // significado de negocio completamente diferente, e a analise pos-run nao
    // conseguia separa-los.
    //
    // INSUFFICIENT_FUNDS -- recusa de NEGOCIO, deterministica. O pagamento foi
    //   avaliado e negado por saldo. Reenviar nao adianta enquanto o saldo nao
    //   mudar. No monolito o cliente e informado (4xx no controller); no
    //   distribuido nao, porque o gateway ja respondeu 202 (ver A30).
    INSUFFICIENT_FUNDS,

    // REJECTED_PUBLISH -- recusa de INFRAESTRUTURA, transitoria. Existe so no
    //   distribuido: o gateway gravou a linha PENDING e a publicacao na fila
    //   foi recusada (x-max-length + reject-publish). O cliente recebeu 503 e
    //   pode reenviar com a mesma chave. Sem este estado, a linha ficava orfa
    //   em PENDING -- 9.077 delas num unico run (ver A31), invisiveis para o
    //   gate contabil porque nenhum dinheiro se moveu.
    //   No monolito o valor existe mas nunca e usado: ele nao publica em fila.
    //   Mantido nos dois para os schemas ficarem identicos (PROTOCOLO-EXPERIMENTAL.md regra 4).
    REJECTED_PUBLISH,

    // FAILED -- qualquer outra falha (ex.: conta inexistente). Mantido para nao
    //   reinterpretar dados antigos.
    FAILED,
    REFUNDED
}
