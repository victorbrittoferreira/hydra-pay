// k6-baseline.js — Run baseline pré-locking (captura do desvio contábil)
// Modelo ABERTO (constant-arrival-rate): a taxa não cai quando o servidor degrada.
// USO OBRIGATÓRIO:
//   k6 run -e TARGET_BASE_URL=http://localhost:8082 k6-baseline.js   (monolito)
//   k6 run -e TARGET_BASE_URL=http://localhost:8081 k6-baseline.js   (distribuído)
// Parâmetros opcionais: -e RATE=800 -e DURATION=5m -e WARMUP=60s -e DUP_RATIO=0
import http from 'k6/http';
import { check, fail } from 'k6';
import { uuidv4 } from './k6-utils-1.4.0.js'; // vendorizado: cliente sem internet (19/08)

const BASE = __ENV.TARGET_BASE_URL;
if (!BASE) {
  throw new Error('TARGET_BASE_URL é obrigatório. Sem default para não repetir a armadilha do 8081.');
}
const RATE = parseInt(__ENV.RATE || '800');       // req/s na fase principal
const DURATION = __ENV.DURATION || '5m';
const WARMUP = __ENV.WARMUP || '60s';
const DUP_RATIO = parseFloat(__ENV.DUP_RATIO || '0'); // fração de requisições com chave repetida (0 = todas únicas)

export const options = {
  scenarios: {
    warmup: {
      executor: 'constant-arrival-rate',
      rate: Math.max(1, Math.floor(RATE / 2)),
      timeUnit: '1s',
      duration: WARMUP,
      preAllocatedVUs: 200,
      maxVUs: 2000,
      tags: { phase: 'warmup' },
    },
    main: {
      executor: 'constant-arrival-rate',
      rate: RATE,
      timeUnit: '1s',
      duration: DURATION,
      startTime: WARMUP,
      preAllocatedVUs: 500,
      maxVUs: 4000,
      tags: { phase: 'main' },
    },
  },
  // Métricas separadas por fase; na análise, usar SOMENTE phase:main.
  thresholds: {
    'http_req_duration{phase:main}': ['p(95)<15000'], // guarda-corpo, não meta
  },
};

function accountId(seq) {
  return String(seq).padStart(8, '0') + '-1111-1111-1111-111111111111';
}

// Pequeno pool de chaves para o modo DUP_RATIO > 0 (reuso deliberado)
const dupPool = [];

export default function () {
  // Par de contas aleatório e distinto entre 1..50000
  const a = Math.floor(Math.random() * 50000) + 1;
  let b = Math.floor(Math.random() * 50000) + 1;
  if (b === a) b = (b % 50000) + 1;

  let key;
  if (DUP_RATIO > 0 && dupPool.length > 10 && Math.random() < DUP_RATIO) {
    key = dupPool[Math.floor(Math.random() * dupPool.length)];
  } else {
    key = uuidv4();
    if (DUP_RATIO > 0 && dupPool.length < 1000) dupPool.push(key);
  }

  const payload = JSON.stringify({
    debitAccountId: accountId(a),
    creditAccountId: accountId(b),
    amount: '10.00',
    currency: 'BRL',
  });

  const res = http.post(`${BASE}/payment`, payload, {
    headers: {
      'Content-Type': 'application/json',
      'Idempotency-Key': key,
    },
    timeout: '30s',
  });

  check(res, {
    'status aceito (200/201/202)': (r) => r.status === 200 || r.status === 201 || r.status === 202,
  });
}

export function handleSummary(data) {
  return {
    'resultado.json': JSON.stringify(data, null, 2),
    stdout: `\n=== RESUMO (inclui warmup; use resultado.json filtrado por phase:main para o artigo) ===\n` +
      `alvo: ${BASE} | rate: ${RATE}/s | duração: ${DURATION} | dup_ratio: ${DUP_RATIO}\n`,
  };
}
