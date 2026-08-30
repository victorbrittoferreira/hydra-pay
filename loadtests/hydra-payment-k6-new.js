/**
 * =============================================================================
 *  Hydra Payment System — Teste de carga (MODELO ABERTO)
 * =============================================================================
 *
 *  Diferenças em relação à versão anterior:
 *
 *   1. Executor `constant-arrival-rate` em vez de VUs fixos + sleep(1).
 *      A taxa de chegada passa a ser IMPOSTA e independente da latência,
 *      portanto a vazão medida deixa de ser uma consequência aritmética do
 *      tempo de resposta (Lei de Little) e passa a medir CAPACIDADE real.
 *
 *   2. Warm-up separado por tag (`phase=warmup` / `phase=measure`). Os
 *      percentis relatados nos thresholds usam apenas a fase de medição,
 *      eliminando a contaminação por JIT/aquecimento de pool.
 *
 *   3. Métrica `dropped_iterations` promovida a threshold. Se ela for > 0,
 *      o GERADOR DE CARGA foi o gargalo, não o sistema — o resultado deve
 *      ser descartado e o teste refeito com MAX_VUS maior ou com o k6 em
 *      outra máquina. Isto é obrigatório reportar no artigo.
 *
 *   4. Correção do bug em que `currency` era engolido por um comentário e
 *      nunca era enviado no payload.
 *
 *   5. Identificação explícita do sistema sob teste (SYSTEM), gravada nas
 *      tags e no nome do relatório — impede a troca de rótulos entre
 *      monolito e distribuído.
 *
 *   6. Suporte opcional a CONTAS QUENTES (HOT_PCT / HOT_SIZE) para exercitar
 *      contenção de lock de linha, que é o gargalo real de um motor de
 *      pagamentos e que o sorteio uniforme mascara.
 *
 * -----------------------------------------------------------------------------
 *  USO
 * -----------------------------------------------------------------------------
 *
 *  Varredura de capacidade (rode cada nível separadamente, nos dois sistemas):
 *
 *    SYSTEM=distribuido TARGET_BASE_URL=http://localhost:8081 RATE=500  k6 run hydra-payment-k6.js
 *    SYSTEM=distribuido TARGET_BASE_URL=http://localhost:8081 RATE=1000 k6 run hydra-payment-k6.js
 *    SYSTEM=distribuido TARGET_BASE_URL=http://localhost:8081 RATE=1500 k6 run hydra-payment-k6.js
 *    SYSTEM=distribuido TARGET_BASE_URL=http://localhost:8081 RATE=2000 k6 run hydra-payment-k6.js
 *    SYSTEM=distribuido TARGET_BASE_URL=http://localhost:8081 RATE=3000 k6 run hydra-payment-k6.js
 *
 *    SYSTEM=monolito    TARGET_BASE_URL=http://localhost:8082 RATE=500  k6 run hydra-payment-k6.js
 *    ... (mesmos níveis)
 *
 *  Cenário de contenção (10% do tráfego concentrado em 10 contas):
 *
 *    SYSTEM=monolito TARGET_BASE_URL=http://localhost:8082 RATE=1000 \
 *      HOT_PCT=10 HOT_SIZE=10 k6 run hydra-payment-k6.js
 *
 *  ATENÇÃO: o k6 consome CPU. Rodando na mesma máquina dos containers ele
 *  compete por recursos e infla a latência medida. Ou execute em outro host,
 *  ou declare essa limitação explicitamente na seção de metodologia.
 * =============================================================================
 */

import http from 'k6/http';
import { check } from 'k6';
import exec from 'k6/execution';
import { Trend, Rate, Counter } from 'k6/metrics';
import { uuidv4 } from 'https://jslib.k6.io/k6-utils/1.4.0/index.js';
import { htmlReport } from 'https://raw.githubusercontent.com/benc-uk/k6-reporter/main/dist/bundle.js';
import { textSummary } from 'https://jslib.k6.io/k6-summary/0.0.2/index.js';

// -----------------------------------------------------------------------------
// Parâmetros de execução (todos sobrescrevíveis por variável de ambiente)
// -----------------------------------------------------------------------------
const SYSTEM    = __ENV.SYSTEM || 'NAO-IDENTIFICADO';
const BASE_URL  = __ENV.TARGET_BASE_URL || 'http://localhost:8081';

const RATE      = Number(__ENV.RATE      || 1000);  // requisições por segundo
const WARMUP_S  = Number(__ENV.WARMUP_S  || 60);    // segundos descartados
const MEASURE_S = Number(__ENV.MEASURE_S || 240);   // segundos medidos
const TIMEOUT   = __ENV.TIMEOUT || '10s';           // timeout por requisição

const ACCOUNTS  = Number(__ENV.ACCOUNTS  || 50000); // total de contas na base
const HOT_PCT   = Number(__ENV.HOT_PCT   || 0);     // % do tráfego em contas quentes
const HOT_SIZE  = Number(__ENV.HOT_SIZE  || 10);    // tamanho do conjunto quente

const MAX_VUS   = Number(__ENV.MAX_VUS   || 3000);
const PRE_VUS   = Number(__ENV.PRE_VUS   || Math.min(Math.max(RATE, 200), MAX_VUS));

const WARMUP_MS = WARMUP_S * 1000;

// -----------------------------------------------------------------------------
// Métricas customizadas
// -----------------------------------------------------------------------------
export const paymentLatency     = new Trend('payment_processing_time', true);
export const paymentSuccessRate = new Rate('payment_success_rate');
export const timeoutCount       = new Counter('error_network_timeout');
export const serverErrorCount   = new Counter('error_server_500');
export const clientErrorCount   = new Counter('error_client_4xx');

// -----------------------------------------------------------------------------
// Opções
// -----------------------------------------------------------------------------
export const options = {
    discardResponseBodies: false, // necessário: validamos o corpo da resposta

    scenarios: {
        carga: {
            executor: 'constant-arrival-rate',
            rate: RATE,
            timeUnit: '1s',
            duration: `${WARMUP_S + MEASURE_S}s`,
            preAllocatedVUs: PRE_VUS,
            maxVUs: MAX_VUS,
            gracefulStop: '30s',
        },
    },

    // Thresholds NÃO abortivos: o objetivo é observar o sistema quebrar,
    // não interromper o experimento. Eles servem como marcadores no relatório.
    //
    // Os percentis abaixo são filtrados pela fase de medição — é ESTE valor
    // que deve ir para a tabela do artigo, não o p95 global.
    thresholds: {
        'http_req_duration{phase:measure}':      ['p(95)<500', 'p(99)<1000'],
        'http_req_failed{phase:measure}':        ['rate<0.01'],
        'payment_success_rate{phase:measure}':   ['rate>0.98'],

        // Se este threshold falhar, o k6 não conseguiu emitir a carga pedida.
        // O resultado do run é INVÁLIDO como medida de capacidade do sistema.
        'dropped_iterations':                    ['count<1'],
    },

    tags: {
        project: 'Hydra-Payment-System',
        system: SYSTEM,
        target_rate: String(RATE),
        hot_pct: String(HOT_PCT),
    },

    summaryTrendStats: ['min', 'med', 'avg', 'p(90)', 'p(95)', 'p(99)', 'max'],
};

// -----------------------------------------------------------------------------
// Geração de contas
// -----------------------------------------------------------------------------
function accountId(seq) {
    return `${String(seq).padStart(8, '0')}-1111-1111-1111-111111111111`;
}

/** Sorteia um índice de conta, respeitando a proporção de contas quentes. */
function pickAccountSeq() {
    if (HOT_PCT > 0 && Math.random() * 100 < HOT_PCT) {
        return Math.floor(Math.random() * HOT_SIZE) + 1;
    }
    return Math.floor(Math.random() * ACCOUNTS) + 1;
}

/**
 * Sorteia um par distinto de contas.
 *
 * Duas correções em relação à versão anterior:
 *  - impede autotransferência (débito == crédito), que exercitaria um caminho
 *    de erro em vez do caminho de pagamento;
 *  - ordena o par por sequência crescente. Isso NÃO substitui a ordenação de
 *    locks no servidor, mas reduz o risco de deadlock A->B / B->A durante o
 *    experimento. A ordenação definitiva precisa existir no ledger.
 */
function pickAccountPair() {
    let a = pickAccountSeq();
    let b = pickAccountSeq();
    let guard = 0;
    while (a === b && guard++ < 10) {
        b = pickAccountSeq();
    }
    if (a === b) b = (a % ACCOUNTS) + 1;
    const [lo, hi] = a < b ? [a, b] : [b, a];
    return { debit: accountId(lo), credit: accountId(hi) };
}

// -----------------------------------------------------------------------------
// Fluxo principal
// -----------------------------------------------------------------------------
export default function () {
    // Fase corrente, derivada do tempo decorrido de teste.
    const elapsedMs = exec.instance.currentTestRunDuration;
    const phase = elapsedMs < WARMUP_MS ? 'warmup' : 'measure';

    const { debit, credit } = pickAccountPair();

    // BUG CORRIGIDO: na versão anterior o campo `currency` ficava dentro de um
    // comentário de linha e nunca era serializado no payload.
    const payload = JSON.stringify({
        debitAccountId: debit,
        creditAccountId: credit,
        amount: (Math.random() * 99 + 1).toFixed(2), // entre 1.00 e 99.99
        currency: 'BRL',
    });

    const params = {
        headers: {
            'Content-Type': 'application/json',
            'Idempotency-Key': uuidv4(),
        },
        timeout: TIMEOUT,
        tags: { name: 'PostPayment', phase: phase },
    };

    const res = http.post(`${BASE_URL}/payment`, payload, params);

    // Classificação de erros
    if (res.status === 0 || res.status === 504) {
        timeoutCount.add(1, { phase });
    } else if (res.status >= 500) {
        serverErrorCount.add(1, { phase });
    } else if (res.status >= 400) {
        clientErrorCount.add(1, { phase });
    }

    const passed = check(
        res,
        {
            'status is 200 or 202': (r) => r.status === 200 || r.status === 202,
            // Nome do check alinhado ao campo efetivamente verificado.
            'response has transactionId': (r) => !!r.body && r.body.includes('transactionId'),
        },
        { phase }
    );

    paymentLatency.add(res.timings.duration, { phase });
    paymentSuccessRate.add(passed, { phase });
}

// -----------------------------------------------------------------------------
// Relatório
// -----------------------------------------------------------------------------
function get(data, metric, field) {
    const m = data.metrics[metric];
    if (!m || !m.values) return null;
    return m.values[field];
}

function fmt(v, digits = 2) {
    return v === null || v === undefined ? 'n/d' : Number(v).toFixed(digits);
}

export function handleSummary(data) {
    const dropped = get(data, 'dropped_iterations', 'count') || 0;
    const reqs = get(data, 'http_reqs', 'count') || 0;
    const achieved = get(data, 'http_reqs', 'rate') || 0;

    const mMed = get(data, 'http_req_duration{phase:measure}', 'med');
    const mP90 = get(data, 'http_req_duration{phase:measure}', 'p(90)');
    const mP95 = get(data, 'http_req_duration{phase:measure}', 'p(95)');
    const mP99 = get(data, 'http_req_duration{phase:measure}', 'p(99)');
    const mMax = get(data, 'http_req_duration{phase:measure}', 'max');
    const failRate = get(data, 'http_req_failed{phase:measure}', 'rate');

    const linha = (k, v) => ` ${k.padEnd(34, '.')}: ${v}`;

    const bloco = [
        '',
        '='.repeat(74),
        ` RESUMO PARA O ARTIGO — sistema: ${SYSTEM} | taxa alvo: ${RATE} req/s`,
        ` (fase de medição: ${MEASURE_S}s, após ${WARMUP_S}s de warm-up descartado)`,
        '='.repeat(74),
        linha('Taxa alvo (req/s)', RATE),
        linha('Taxa efetiva média (req/s)', fmt(achieved)),
        linha('Requisições totais', reqs),
        linha('Iterações descartadas', dropped),
        '',
        linha('Latência mediana (ms)', fmt(mMed)),
        linha('Latência p90 (ms)', fmt(mP90)),
        linha('Latência p95 (ms)', fmt(mP95)),
        linha('Latência p99 (ms)', fmt(mP99)),
        linha('Latência máxima (ms)', fmt(mMax)),
        '',
        // Taxa de erro em PONTO PERCENTUAL. A versão anterior do artigo reportou
        // a fração crua com o símbolo "%" colado, errando por um fator de 100.
        linha('Taxa de erro (%)', failRate === null ? 'n/d' : fmt(failRate * 100, 4)),
        linha('Contenção — % em contas quentes', HOT_PCT === 0 ? 'desativado' : `${HOT_PCT}% em ${HOT_SIZE} contas`),
        '='.repeat(74),
        dropped > 0
            ? ` ATENÇÃO: ${dropped} iterações descartadas. O k6 não sustentou a taxa\n` +
            ' pedida. Este run NÃO mede a capacidade do sistema — aumente MAX_VUS\n' +
            ' ou execute o gerador de carga em outra máquina, e repita.'
            : ' OK: nenhuma iteração descartada — a taxa alvo foi efetivamente emitida.',
        '='.repeat(74),
        ` Fim da carga: ${new Date().toISOString()}`,
        ' Inicie AGORA a medição de drenagem da fila (ver medir-drenagem.sh).',
        '='.repeat(74),
        '',
    ].join('\n');

    const slug = `${SYSTEM}-rate${RATE}${HOT_PCT > 0 ? `-hot${HOT_PCT}` : ''}`;

    return {
        [`relatorio-${slug}.html`]: htmlReport(data),
        [`resultado-${slug}.json`]: JSON.stringify(data, null, 2),
        stdout: textSummary(data, { indent: ' ', enableColors: true }) + bloco,
    };
}
