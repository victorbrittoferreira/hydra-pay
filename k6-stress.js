// k6-stress.js — Experimento de estresse: RATE fixo alto, medir até quando o sistema aguenta.
//
// ============================================================================
// DOIS PERFIS DE CARGA (PROFILE) — introduzidos em 18/08, backlog item 0-ZERO
// ============================================================================
//
//   PROFILE=uniforme   (DEFAULT)  Comportamento IDÊNTICO ao de todos os runs
//                                 anteriores. Não mexer: é o que torna os runs
//                                 de 16-17/08 comparáveis com os próximos.
//
//   PROFILE=realista              Acrescenta hot wallet e reenvio com a mesma
//                                 chave de idempotência. Ver
//                                 EXPERIMENTO-CARGA-REALISTA.md.
//
// POR QUE o perfil realista existe (0-ZERO): com 50.000 contas sorteadas
// uniformemente, a contenção de linha é de ~0,2%. O `SELECT ... FOR UPDATE`
// (T-05) praticamente nunca bloqueia, e a chave de idempotência sendo sempre
// nova faz o cache nunca dar hit. Ou seja: os dois mecanismos mais críticos do
// motor de pagamento NUNCA são exercitados. O perfil uniforme mede um regime
// só — vazão sob contenção desprezível.
//
// USO OBRIGATÓRIO (TARGET_BASE_URL sempre explícito, sem default):
//   k6 run -e TARGET_BASE_URL=http://IP:8082 k6-stress.js                    (uniforme)
//   k6 run -e TARGET_BASE_URL=http://IP:8081 -e PROFILE=realista k6-stress.js
//
// Parâmetros: -e RATE=1000 -e DURATION=15m -e WARMUP=30s
//             -e PROFILE=uniforme|realista
//             -e HOT_ACCOUNTS=5 -e HOT_RATIO=0.2 -e RETRY=1
import http from 'k6/http';
import { check, sleep } from 'k6';
import { Counter, Trend } from 'k6/metrics';
import { uuidv4 } from './k6-utils-1.4.0.js'; // vendorizado: cliente sem internet (19/08)

const BASE = __ENV.TARGET_BASE_URL;
if (!BASE) {
  throw new Error('TARGET_BASE_URL é obrigatório. Sem default — não repetir a troca 8081/8082.');
}
const RATE = parseInt(__ENV.RATE || '1000');
const DURATION = __ENV.DURATION || '15m'; // teto duro: "aguentar para sempre" não é resultado
const WARMUP = __ENV.WARMUP || '30s';

const PROFILE = (__ENV.PROFILE || 'uniforme').toLowerCase();
if (PROFILE !== 'uniforme' && PROFILE !== 'realista') {
  throw new Error(`PROFILE inválido: "${PROFILE}". Use uniforme ou realista.`);
}
const REALISTA = PROFILE === 'realista';

const TOTAL_CONTAS = 50000;

// --- Hot wallet -------------------------------------------------------------
// FAIXA RESERVADA E DECLARADA, não sorteada: as HOT_ACCOUNTS últimas contas do
// seed (49996..50000 com o default de 5).
//
// POR QUE O FIM DA FAIXA, E NÃO O COMEÇO — isto muda o resultado, então não é
// detalhe de gosto. As duas contas são travadas em ordem determinística de UUID
// (menor primeiro) para evitar deadlock, tanto no ProcessPaymentService quanto
// no SettlePaymentService. Como os IDs são lpad(seq,8), uma conta quente no FIM
// da faixa tem o maior UUID e portanto é SEMPRE a SEGUNDA trava adquirida — o
// lock dela é segurado pelo MENOR intervalo possível.
//
// Escolha conservadora de propósito: se a divergência entre as arquiteturas
// aparecer mesmo assim, ela é da arquitetura e não um artefato da ordem de
// travamento que nós mesmos escolhemos. Uma conta quente no começo da faixa
// seria travada primeiro e segurada durante o segundo findByIdForUpdate,
// inflando artificialmente a serialização.
// 23/08: hot wallet REFORCADO. Com 5 contas a 20%, cada uma via 4% do fluxo
// (~40 req/s) e a contencao medida ficou fraca: `esperando_lock` entre 0 e 7,
// em 12 de 617 amostras. O estimulo existia e era mensuravel, mas nao chegava
// perto de dominar o Postgres. Default agora: 3 contas a 30% = 10% cada
// (~100 req/s por conta), 2,5x mais concentracao.
const HOT_ACCOUNTS = parseInt(__ENV.HOT_ACCOUNTS || '3');
const HOT_RATIO = parseFloat(__ENV.HOT_RATIO || '0.30');

// HOT_DEBITO_RATIO (23/08): fracao das operacoes quentes em que a lojista e
// DEBITADA em vez de creditada.
//
// POR QUE: ate agora a conta quente so recebia. Um lojista real tambem paga
// fornecedor e faz saque -- e e o debito na MESMA linha que cria contencao de
// verdade, porque duas transacoes disputam a conta em direcoes opostas dentro
// do `SELECT ... FOR UPDATE`. So creditando, a serializacao e mais branda.
//
// VALIDACAO CONTABIL: continua trivial. O saldo final de cada conta quente e
// `saldo_inicial + creditos - debitos`, e ambos estao em `ledger_entries` por
// conta. Ver consulta 7 do check-contabil.sql, ajustada para os dois sentidos.
const HOT_DEBITO_RATIO = parseFloat(__ENV.HOT_DEBITO_RATIO || '0.35');
const COLD_MAX = TOTAL_CONTAS - HOT_ACCOUNTS; // 49995: faixa fria, nunca é lojista
const HOT_MIN = COLD_MAX + 1;                 // 49996

// --- Reenvio com a mesma chave ---------------------------------------------
// Limitado a UMA retentativa. Cliente real retenta mais, mas em modelo aberto
// (constant-arrival-rate) cada retentativa amplifica a carga JUSTAMENTE durante
// a degradação — a taxa de chegada deixaria de ser a variável independente que
// controlamos. Uma retentativa exercita o caminho sem perder o controle do
// experimento. Custo declarado: a retentativa ocupa o mesmo VU por mais tempo,
// então consome do mesmo orçamento de maxVUs e pode elevar dropped_iterations.
const RETRY = (__ENV.RETRY || (REALISTA ? '1' : '0')) === '1';
const RETRY_BACKOFF_S = parseFloat(__ENV.RETRY_BACKOFF || '0.5');

// RETRY_MAX (23/08): quantas retentativas apos FALHA REAL. Antes era fixo em 1.
// Cliente real tenta mais de uma vez, com espera crescente.
// TETO DELIBERADO: em modelo aberto cada retentativa amplifica a carga
// JUSTAMENTE durante a degradacao, e a taxa de chegada deixaria de ser a
// variavel independente. O backoff dobra a cada tentativa para limitar isso.
const RETRY_MAX = parseInt(__ENV.RETRY_MAX || (REALISTA ? '3' : '1'));

// REJEITA_RATIO (23/08, backlog 0-ZERO-B): fracao das requisicoes que pede um
// valor ALEM do saldo, para exercitar o caminho de INSUFFICIENT_FUNDS.
//
// POR QUE ASSIM E NAO SEMEANDO CONTAS ZERADAS: mexer no data.sql quebraria a
// invariante `sum(balance) = 5.000.000.000,00`, que e o gate de integridade de
// todo run. Pedindo um valor absurdo sobre uma conta normal, a rejeicao ocorre
// sem tocar na semente e sem mover um centavo -- a invariante fica intacta.
//
// ASSIMETRIA QUE ISTO EXPOE (e o motivo de existir): o monolito trata
// InsufficientFundsException no PaymentController e devolve 4xx AO CLIENTE. O
// distribuido a trata no SettlePaymentService, dentro do ledger -- o gateway ja
// respondeu 202 e o cliente NUNCA fica sabendo que o pagamento foi recusado.
// A transacao e gravada com status FAILED e so.
//
// VALIDACAO: `select status, count(*) from transactions group by status`.
// No distribuido, esperado FAILED ~= REJEITA_RATIO x aceitos. No monolito,
// esperado ZERO linha FAILED e o mesmo numero em outcome_rejeitado do cliente.
const REJEITA_RATIO = parseFloat(__ENV.REJEITA_RATIO || '0');
const REJEITA_VALOR = __ENV.REJEITA_VALOR || '9999999.00';

// HTTP_TIMEOUT (19/08, backlog 0-ZERO-E): timeout da requisicao HTTP.
// Default '30s' = comportamento identico aos runs de 19/08. Existe como
// parametro porque ele e SUSPEITO de explicar a divergencia entre a serie de
// 16/08 (que rodava sem 'timeout' nos params, valendo o default do k6, 60s) e a
// de 19/08. Parametrizar permite isolar UMA variavel em vez de trocar o script
// inteiro.
// NOTA DOS AUTORES (19/08): 30s ja e considerado alto para um sistema de
// pagamentos e 60s, intoleravel. Se este parametro provar ter efeito, a escolha
// correta NAO e voltar ao valor que produz o melhor numero -- e fixar o valor
// defensavel e refazer a serie inteira com ele, monolito incluido.
const HTTP_TIMEOUT = __ENV.HTTP_TIMEOUT || '30s';

// ============================================================================
// REENVIO DE REQUISICOES BEM-SUCEDIDAS (22/08, backlog 0-ZERO-K)
// ============================================================================
// POR QUE ISTO EXISTE: ate 22/08 o perfil realista so reenviava quando a
// requisicao ORIGINAL FALHAVA. Medido na bateria de 22/08: 179 reenvios no
// monolito e 329 no distribuido sobre ~906 mil requisicoes cada -- 0,036%. E
// quando a original falha, a chave frequentemente nunca chegou a existir, entao
// o reenvio e legitimamente um pagamento novo. Resultado: outcome_replay = 0
// nos dois sistemas. O CAMINHO DE IDEMPOTENCIA NUNCA FOI EXECUTADO.
//
// Um cliente real reenvia por motivos que nada tem a ver com falha do servidor:
// timeout de rede do lado dele, usuario clicando duas vezes, retry automatico
// de gateway, app reabrindo. Nesses casos a original FOI processada e a chave
// EXISTE -- que e exatamente o cenario para o qual a idempotencia foi feita.
//
// REPLAY_RATIO: fracao das requisicoes ACEITAS que sera reenviada.
// Default 0 = desligado, entao os perfis uniforme e realista atuais ficam
// BYTE-COMPATIVEIS com toda a serie anterior. So liga quando pedido.
const REPLAY_RATIO = parseFloat(__ENV.REPLAY_RATIO || '0');

// REPLAY_AGE_S: idade minima, em segundos, antes de reenviar.
//
// ESTE PARAMETRO DECIDE QUAL DEFEITO O TESTE ENXERGA -- medicao de 22/08:
//   906.867 chaves criadas = 680.454 despejadas + 226.413 expiradas (soma exata)
//   com ~222 mil chaves vivas em regime e entrada de ~1000/s,
//   uma chave sobrevive ~222 s (~3,7 min) antes do LRU despeja-la.
//
//   REPLAY_AGE_S pequeno (2-5 s)  -> a chave SEMPRE existe.
//        Testa o CAMINHO FELIZ e a divergencia arquitetural:
//        dist grava complete() no aceite -> reenvio volta 202 do Redis;
//        mono so grava apos liquidar -> reenvio cai em 409 IN_PROGRESS.
//        Nenhum dos dois esta errado; nunca foi medido.
//
//   REPLAY_AGE_S grande (>240 s)  -> a chave provavelmente FOI DESPEJADA.
//        Testa o defeito de A18: o reenvio vira PAGAMENTO NOVO.
//        A prova nao vem do cliente (os dois casos respondem 202) -- vem do
//        SERVIDOR, contando duplicatas de idempotency_key em transactions.
const REPLAY_AGE_S = parseFloat(__ENV.REPLAY_AGE || '3');

// Buffer por VU. Reenvio com idade alta NAO pode usar sleep: a 5% de 1000/s
// com 240 s de espera seriam ~12.000 VUs presos, acima do teto de 6.000 e a
// taxa de chegada deixaria de ser a variavel independente. Em vez disso cada VU
// guarda as chaves que emitiu e reenvia as que ja passaram da idade, sem
// bloquear. Amostrado e limitado para nao crescer sem controle.
const REPLAY_BUFFER_MAX = parseInt(__ENV.REPLAY_BUFFER_MAX || '64');
let bufferReplay = [];

// VALOR_MODO (22/08): 'fixo' (10.00, como toda a serie anterior) ou 'variado'.
// Seguro de variar porque TODAS as contas comecam com R$ 100.000,00 -- o valor
// nao altera a taxa de rejeicao, que foi a objecao que adiou o 0-ZERO-B.
const VALOR_MODO = (__ENV.VALOR_MODO || 'fixo').toLowerCase();
function sortearValor(rejeitar) {
  // Valor deliberadamente acima de qualquer saldo, para exercitar o caminho de
  // INSUFFICIENT_FUNDS sem tocar na semente (ver REJEITA_RATIO).
  if (rejeitar) return REJEITA_VALOR;
  if (VALOR_MODO !== 'variado') return '10.00';
  // Distribuicao grosseira de varejo: muitos valores pequenos, cauda longa.
  const r = Math.random();
  let centavos;
  if (r < 0.70)      centavos = 100 + Math.floor(Math.random() * 4900);      // R$ 1 - 50
  else if (r < 0.95) centavos = 5000 + Math.floor(Math.random() * 45000);    // R$ 50 - 500
  else               centavos = 50000 + Math.floor(Math.random() * 450000);  // R$ 500 - 5000
  return (centavos / 100).toFixed(2);
}

// ============================================================================
// Métricas de desfecho
// ============================================================================
// POR QUE ISTO EXISTE: no perfil realista o sistema passa a responder 409
// (IN_PROGRESS) e 503 (BACKLOG_FULL) por estar CERTO, não por estar quebrado.
// O gate `http_req_failed < 1%` reprovaria um run em que o sistema se comportou
// exatamente como deveria. Separar desfecho correto de falha real é
// pré-requisito para o perfil realista dizer qualquer coisa.
const oAceito = new Counter('outcome_aceito');            // 200/201/202 de primeira
const oReplay = new Counter('outcome_replay');            // 2xx na retentativa: idempotência funcionou
const oInProgress = new Counter('outcome_in_progress');   // 409 IDEMPOTENCY_IN_PROGRESS
const oConflito = new Counter('outcome_conflito');        // 409 IDEMPOTENCY_CONFLICT (não deveria ocorrer)
const oRejeitado = new Counter('outcome_rejeitado');      // 4xx de negócio (422/404/400)
const oBacklogFull = new Counter('outcome_backlog_full');
// 23/08: os dois 503 tem causas DIFERENTES e eram contados juntos.
//   BACKLOG_FULL    -> a FILA encheu (x-max-length + reject-publish). So o dist.
//   ADMISSION_LIMIT -> o TETO DE REQUISICOES EM VOO do proprio servico (0-ZERO-H).
// No run 2026-08-23h houve 373.386 respostas 503 e nao foi possivel dizer a
// proporcao entre elas: `http_ativas` bateu exatos 500 (o teto) E a fila chegou
// a 19.962 de 20.000. Os dois ocorreram; qual dominou, nao se sabe.
const oAdmissao = new Counter('outcome_admissao'); // 503 BACKLOG_FULL (backpressure do dist)
const oFalha = new Counter('outcome_falha');              // timeout / status 0 / 5xx que PERSISTE
const cRetentativas = new Counter('retentativas');
// Reenvio de requisicao ACEITA (0-ZERO-K). Separado de `retentativas`, que
// conta reenvio apos FALHA -- sao caminhos diferentes e nao devem se misturar.
const cReplayEnviado = new Counter('replay_enviado');
const cReplay2xx = new Counter('replay_2xx');
const cReplay409 = new Counter('replay_409');
const cReplayOutro = new Counter('replay_outro');
const tReplayIdade = new Trend('replay_idade_s');
const tHot = new Trend('duracao_hot', true);              // latência só do caminho quente
const tCold = new Trend('duracao_cold', true);

export const options = {
  scenarios: {
    warmup: {
      executor: 'constant-arrival-rate',
      rate: Math.max(1, Math.floor(RATE / 4)),
      timeUnit: '1s',
      duration: WARMUP,
      preAllocatedVUs: 200,
      maxVUs: 3000,
      tags: { phase: 'warmup' },
    },
    stress: {
      executor: 'constant-arrival-rate',
      rate: RATE,
      timeUnit: '1s',
      duration: DURATION,
      startTime: WARMUP,
      preAllocatedVUs: 1000,
      // maxVUs é DELIBERADAMENTE o mesmo nos dois perfis. Aumentá-lo para o
      // realista (por causa das retentativas) introduziria uma segunda variável
      // entre os perfis e a comparação entre eles perderia o sentido.
      maxVUs: 6000,
      tags: { phase: 'stress' },
    },
  },
  // Sem thresholds que abortem o processo — queremos ver a curva completa até o fim do teto.
};

function accountId(seq) {
  return String(seq).padStart(8, '0') + '-1111-1111-1111-111111111111';
}

// Devolve { debito, credito, quente } conforme o perfil.
function sortearPar() {
  if (REALISTA && Math.random() < HOT_RATIO) {
    const lojista = HOT_MIN + Math.floor(Math.random() * HOT_ACCOUNTS);
    const fria = Math.floor(Math.random() * COLD_MAX) + 1;

    // 23/08: a lojista agora tambem PAGA (debito), nao so recebe.
    // E o debito e o credito disputando a MESMA linha que geram contencao real
    // no `SELECT ... FOR UPDATE`; so creditando, a serializacao e branda.
    // A reconciliacao continua trivial: `ledger_entries` guarda os dois sentidos
    // por conta, entao saldo_final = inicial + creditos - debitos.
    if (Math.random() < HOT_DEBITO_RATIO) {
      return { debito: lojista, credito: fria, quente: true };
    }
    return { debito: fria, credito: lojista, quente: true };
  }

  // Caminho frio. No perfil realista o sorteio exclui a faixa quente para que
  // as lojistas recebam SÓ pelo caminho quente (fração exata = HOT_RATIO).
  // No perfil uniforme o sorteio é sobre as 50.000, idêntico ao original.
  const teto = REALISTA ? COLD_MAX : TOTAL_CONTAS;
  const a = Math.floor(Math.random() * teto) + 1;
  let b = Math.floor(Math.random() * teto) + 1;
  if (b === a) b = (b % teto) + 1;
  return { debito: a, credito: b, quente: false };
}

// Classifica a resposta. Devolve true se o desfecho é aceitável (o sistema
// respondeu, certo ou errado do ponto de vista de negócio) e false se é falha
// real de infraestrutura (timeout, conexão, 5xx).
function classificar(res, contar) {
  const s = res.status;
  if (s === 200 || s === 201 || s === 202) {
    if (contar) oAceito.add(1);
    return true;
  }
  if (s === 409) {
    // O corpo distingue os dois 409. IN_PROGRESS é o comportamento correto do
    // monolito quando chega uma retentativa enquanto a original ainda liquida.
    const corpo = res.body || '';
    if (corpo.indexOf('IDEMPOTENCY_IN_PROGRESS') >= 0) oInProgress.add(1);
    else oConflito.add(1);
    return true;
  }
  if (s === 503) {
    // Backpressure funcionando -- nao e defeito. Mas HA DOIS tipos, e o corpo
    // e a unica forma de distingui-los: o filtro de admissao devolve
    // {"code":"ADMISSION_LIMIT",...} e a fila cheia devolve BACKLOG_FULL.
    const corpo = res.body || '';
    if (corpo.indexOf('ADMISSION_LIMIT') >= 0) {
      if (contar) oAdmissao.add(1);
    } else {
      if (contar) oBacklogFull.add(1);
    }
    return true;
  }
  if (s >= 400 && s < 500) {
    oRejeitado.add(1);
    return true;
  }
  return false; // 0 (timeout/conexão) e 5xx
}

// Reenvia UMA requisicao aceita que ja passou de REPLAY_AGE_S. Nao bloqueia:
// consome do buffer do proprio VU. Ver 0-ZERO-K.
function drenarReplay() {
  if (REPLAY_RATIO <= 0 || bufferReplay.length === 0) return;
  const agora = Date.now() / 1000;
  if (agora - bufferReplay[0].t < REPLAY_AGE_S) return;

  const item = bufferReplay.shift();
  cReplayEnviado.add(1);
  tReplayIdade.add(agora - item.t);

  const r = http.post(`${BASE}/payment`, item.payload, {
    headers: { 'Content-Type': 'application/json', 'Idempotency-Key': item.chave },
    timeout: HTTP_TIMEOUT,
    tags: { path: 'replay', tentativa: 'replay' },
  });

  // ATENCAO na leitura: 2xx aqui NAO prova que houve reconhecimento. O
  // distribuido devolve 202 tanto para "ja vi esta chave" quanto para
  // "aceitei um pagamento novo". A prova esta no SERVIDOR: contar duplicatas
  // de idempotency_key em transactions. Ver A18 / 0-ZERO-K.
  if (r.status >= 200 && r.status < 300) cReplay2xx.add(1);
  else if (r.status === 409) cReplay409.add(1);
  else cReplayOutro.add(1);
}

export default function () {
  drenarReplay();

  const par = sortearPar();
  const chave = uuidv4();
  const rejeitar = REALISTA && REJEITA_RATIO > 0 && Math.random() < REJEITA_RATIO;

  const payload = JSON.stringify({
    debitAccountId: accountId(par.debito),
    creditAccountId: accountId(par.credito),
    amount: sortearValor(rejeitar),
    currency: 'BRL',
  });
  const params = {
    headers: { 'Content-Type': 'application/json', 'Idempotency-Key': chave },
    timeout: HTTP_TIMEOUT,
    tags: { path: par.quente ? 'hot' : 'cold', tentativa: '1' },
  };

  const res = http.post(`${BASE}/payment`, payload, params);

  if (par.quente) tHot.add(res.timings.duration);
  else tCold.add(res.timings.duration);

  // Check original preservado com o MESMO nome e a MESMA semântica, para que a
  // taxa de `checks` continue comparável com os runs de 16-17/08.
  check(res, { 'status aceito (200/201/202)': (r) => r.status === 200 || r.status === 201 || r.status === 202 });

  const ok = classificar(res, true);

  if (ok || !RETRY) {
    if (!ok) oFalha.add(1);
    // Guarda a chave para reenvio posterior (0-ZERO-K). So requisicoes ACEITAS
    // entram: e nelas que a chave existe do lado do servidor, que e o cenario
    // que a idempotencia deveria cobrir.
    if (ok && REPLAY_RATIO > 0 && Math.random() < REPLAY_RATIO
        && bufferReplay.length < REPLAY_BUFFER_MAX) {
      bufferReplay.push({ chave: chave, payload: payload, t: Date.now() / 1000 });
    }
    return;
  }

  // ---- Retentativa apos FALHA REAL, com a MESMA Idempotency-Key -----------
  //
  // 23/08: passou de UMA tentativa fixa para RETRY_MAX, com backoff que DOBRA.
  // Cliente real nao desiste na primeira. O teto e o backoff crescente existem
  // porque em modelo aberto cada retentativa amplifica a carga justamente
  // durante a degradacao -- sem eles, a taxa de chegada deixaria de ser a
  // variavel independente do experimento.
  //
  // SO CHEGA AQUI SE `ok == false`, ou seja: timeout (status 0) ou 5xx.
  // NAO e retentado, por serem desfechos ESPERADOS e nao falhas:
  //   409 IN_PROGRESS  -> a original ainda esta liquidando; retentar so piora
  //   409 CONFLICT     -> payload diferente com a mesma chave; retentar e erro
  //   503 BACKLOG_FULL -> backpressure funcionando; retentar amplifica a carga
  //   4xx (inclui INSUFFICIENT_FUNDS) -> rejeicao de negocio, deterministica
  // Todos esses ja retornam `true` em classificar() e contam no seu proprio
  // balde, nunca em outcome_falha.
  let espera = RETRY_BACKOFF_S;
  let sucesso = false;

  for (let tentativa = 2; tentativa <= RETRY_MAX + 1; tentativa++) {
    cRetentativas.add(1);
    sleep(espera);
    espera *= 2;

    const rN = http.post(`${BASE}/payment`, payload, {
      headers: { 'Content-Type': 'application/json', 'Idempotency-Key': chave },
      timeout: HTTP_TIMEOUT,
      tags: { path: par.quente ? 'hot' : 'cold', tentativa: String(tentativa) },
    });

    if (classificar(rN, false)) {
      // Desfecho definido. 2xx aqui e a idempotencia devolvendo a resposta da
      // original (replay); 4xx/409/503 sao desfechos esperados. Em qualquer
      // caso a requisicao terminou e NAO conta como falha.
      if (rN.status >= 200 && rN.status < 300) oReplay.add(1);
      sucesso = true;
      break;
    }
  }

  // So e FALHA REAL se a original e TODAS as retentativas falharam.
  if (!sucesso) oFalha.add(1);

  check(null, { 'retentativa teve desfecho definido': () => sucesso });
}

export function handleSummary(data) {
  const m = data.metrics || {};
  const v = (nome) => (m[nome] && m[nome].values ? (m[nome].values.count || 0) : 0);

  return {
    'resultado-stress.json': JSON.stringify(data, null, 2),
    stdout:
      `\n=== ESTRESSE: ${BASE} | perfil=${PROFILE} | rate=${RATE}/s | duração=${DURATION} ===\n` +
      (REALISTA
        ? `hot: ${HOT_ACCOUNTS} contas (${HOT_MIN}..${TOTAL_CONTAS}) recebendo ${HOT_RATIO * 100}% | retentativa: ${RETRY ? 'sim' : 'não'}\n`
        : `sorteio uniforme sobre ${TOTAL_CONTAS} contas | sem retentativa\n`) +
      `\n--- desfechos ---\n` +
      `aceito .......... ${v('outcome_aceito')}\n` +
      `replay .......... ${v('outcome_replay')}   (retentativa respondida com sucesso)\n` +
      `in_progress ..... ${v('outcome_in_progress')}\n` +
      `conflito ........ ${v('outcome_conflito')}\n` +
      `rejeitado ....... ${v('outcome_rejeitado')}\n` +
      `backlog_full .... ${v('outcome_backlog_full')}   <- a FILA encheu\n` +
      `admissao ........ ${v('outcome_admissao')}   <- teto de requisicoes em voo (0-ZERO-H)\n` +
      `FALHA REAL ...... ${v('outcome_falha')}   <- este é o numerador do gate, não http_req_failed\n` +
      `retentativas .... ${v('retentativas')}\n` +
      (v('replay_enviado') > 0
        ? `\n--- reenvio de ACEITAS (0-ZERO-K) ---\n` +
          `replay enviado .. ${v('replay_enviado')}  (idade media ${(data.metrics.replay_idade_s ? data.metrics.replay_idade_s.values.avg : 0).toFixed(1)}s)\n` +
          `  2xx ........... ${v('replay_2xx')}   <- NAO prova reconhecimento; conferir duplicatas no BANCO\n` +
          `  409 ........... ${v('replay_409')}   <- idempotencia reconheceu\n` +
          `  outro ......... ${v('replay_outro')}\n`
        : '') +
      `\nGate de validade: ver EXPERIMENTO-CARGA-REALISTA.md (http_req_failed NÃO serve no perfil realista).\n`,
  };
}
