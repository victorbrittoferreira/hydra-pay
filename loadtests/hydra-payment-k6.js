import http from 'k6/http';
import { check, sleep, group } from 'k6';
import { Trend, Rate, Counter } from 'k6/metrics';
import { htmlReport } from 'https://raw.githubusercontent.com/benc-uk/k6-reporter/main/dist/bundle.js';
import { textSummary } from 'https://jslib.k6.io/k6-summary/0.0.2/index.js';

// --- Configurações de Ambiente ---
const baseUrl = __ENV.TARGET_BASE_URL || 'http://localhost:8081';

// --- Métricas Customizadas ---
// Latência específica do domínio de pagamentos
export const paymentLatency = new Trend('payment_processing_time', true); 
// Taxa de sucesso de negócio (status 200/202)
export const paymentSuccessRate = new Rate('payment_success_rate');
// Contador de erros de Timeout (Rede/Gargalo)
export const timeoutCount = new Counter('error_network_timeout');
// Contador de erros de Servidor (500)
export const serverErrorCount = new Counter('error_server_500');

// --- Configurações de Carga (Options) ---
export const options = {
  // stages: [
  //   { duration: '30s', target: 100 },  // Ramp-up inicial
  //   { duration: '1m', target: 500 },   // Carga constante intermediária
  //   { duration: '30s', target: 1000 }, // Pico de carga
  //   { duration: '1m', target: 1000 },  // Sustentação do pico
  //   { duration: '30s', target: 0 },    // Ramp-down
  // ],
  vus: 1200,
  duration: '5m',
  thresholds: {
    'http_req_duration': ['p(95)<500', 'p(99)<1000'], // Latência geral de rede
    'payment_processing_time': ['p(95)<400'],         // Latência específica do domínio
    'payment_success_rate': ['rate>0.98'],            // Negócio: tolerância de 2% de erro
    'error_server_500': ['count<10'],                 // Abortar se houver muitos erros 500
  },
  tags: {
    project: 'Hydra-Payment-System',
    env: 'POC-Performance',
  },
};

// --- Funções Auxiliares ---
function randomIdempotencyKey() {
  return crypto.randomUUID();
}

function randomAccountId() {
  const randomSequence = Math.floor(Math.random() * 50000) + 1;
  const paddedSequence = String(randomSequence).padStart(8, '0');
  return `${paddedSequence}-1111-1111-1111-111111111111`;
}

// --- Fluxo de Teste Principal ---
export default function () {

  group('Transação de Pagamento', function () {
    const url = `${baseUrl}/payment`;
    const payload = JSON.stringify({
      creditAccountId: randomAccountId(),
      debitAccountId: randomAccountId(),
      amount: (Math.random() * 99 + 1).toFixed(2),  // Entre 1.00 e 99.99    currency: 'BRL',
  });

    const params = {
      headers: {
    'Content-Type': 'application/json',
    'Idempotency-Key': randomIdempotencyKey(),
      },
      tags: { name: 'PostPayment' }, // Nomeia a requisição no relatório
  };

    const res = http.post(url, payload, params);

    // 1. Registrar Latência de Domínio
    paymentLatency.add(res.timings.duration);

    // 2. Avaliar Erros Específicos
    if (res.status === 0 || res.status === 504) {
      timeoutCount.add(1);
    } else if (res.status >= 500) {
      serverErrorCount.add(1);
    }

    // 3. Checagens de Validação
  const passed = check(res, {
    'status is 200 or 202': (r) => r.status === 200 || r.status === 202,
      'response has paymentId': (r) => r.body && r.body.includes('transactionId'),
  });

    // 4. Registrar Taxa de Sucesso
    paymentSuccessRate.add(passed);
  });

  // Aguardar 1 segundo entre as iterações de cada VU para não sobrecarregar
  sleep(1);
}

// --- Geração do Relatório ---
export function handleSummary(data) {
  return {
    "relatorio-performance-completo.html": htmlReport(data),
    stdout: textSummary(data, { indent: " ", enableColors: true }),
  };
}