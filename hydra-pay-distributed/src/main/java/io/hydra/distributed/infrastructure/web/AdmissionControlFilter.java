package io.hydra.distributed.infrastructure.web;

import jakarta.servlet.Filter;
import jakarta.servlet.FilterChain;
import jakarta.servlet.ServletException;
import jakarta.servlet.ServletRequest;
import jakarta.servlet.ServletResponse;
import jakarta.servlet.http.HttpServletResponse;
import org.springframework.beans.factory.annotation.Value;
import org.springframework.boot.web.servlet.FilterRegistrationBean;
import org.springframework.core.Ordered;
import org.springframework.http.HttpStatus;
import org.springframework.http.MediaType;
import org.springframework.stereotype.Component;

import java.io.IOException;
import java.util.concurrent.Semaphore;
import java.util.concurrent.atomic.AtomicLong;

/**
 * Controle de admissao -- backlog 0-ZERO-H.
 *
 * POR QUE EXISTE, com o numero que motivou (ACHADOS A25):
 * medido em 23/08 no sistema saudavel, o gateway servia uma requisicao em
 * 245 ms mantendo 178 simultaneas, com picos de 1.500 -- enquanto o k6 media
 * p95 na casa dos segundos. A diferenca era tempo ESPERANDO para ser atendido,
 * nao sendo atendido. O pool de conexoes nunca teve fila (0 de 30): o gargalo
 * era admissao.
 *
 * Duas causas estruturais, ambas sempre presentes:
 *   1. virtual threads nao impoem limite de admissao -- o servico aceita tudo;
 *   2. o gerador usa modelo aberto (constant-arrival-rate): envia 1000/s
 *      independentemente de o servidor acompanhar.
 * Juntas, qualquer lentidao transitoria vira acumulo, e o acumulo vira mais
 * lentidao. Nao ha freio.
 *
 * O QUE ISTO FAZ: limita requisicoes EM VOO. Acima do teto, devolve 503
 * imediato em vez de aceitar e enfileirar. Converte espera INDETERMINADA (o
 * cliente nao sabe se o pagamento saiu) em recusa DETERMINADA (nao saiu, pode
 * reenviar com a mesma chave de idempotencia com seguranca).
 *
 * ISSO NAO PERDE TRANSACAO: no run de referencia, 162.584 requisicoes ficaram
 * sem resposta ate o timeout -- elas ja nao estavam sendo servidas. Recusa-las
 * em ~50 ms em vez de pendura-las por 30 s e ganho puro.
 *
 * DIMENSIONAMENTO do default (500):
 *   Lei de Little, L = lambda x W. A 1000 req/s com servico de 245 ms, a
 *   concorrencia natural e ~245. O medido em regime saudavel foi 178 de media.
 *   500 da ~2x de margem sobre o sustentado, e limita a latencia de fila: com
 *   N em voo e vazao X, a espera e N/X -- 500/1000 = 500 ms de teto.
 *   Acima disso o sistema ja nao estava servindo, so acumulando.
 *
 * SIMETRICO nos dois sistemas (PROTOCOLO-EXPERIMENTAL.md regra 4): ambos usam virtual threads e
 * ambos tem o mesmo problema de admissao ilimitada. Desligar: teto = 0.
 */
@Component
public class AdmissionControlFilter implements Filter {

    private final int limite;
    private final Semaphore vagas;
    private final AtomicLong recusadas = new AtomicLong();

    public AdmissionControlFilter(@Value("${hydra.admission.max-in-flight:500}") int limite) {
        this.limite = limite;
        this.vagas = new Semaphore(Math.max(limite, 1), false);
    }

    @Override
    public void doFilter(ServletRequest req, ServletResponse res, FilterChain chain)
            throws IOException, ServletException {
        if (limite <= 0) {           // desligado: comportamento anterior
            chain.doFilter(req, res);
            return;
        }
        if (!vagas.tryAcquire()) {   // sem espera: ou entra agora, ou e recusada
            recusadas.incrementAndGet();
            HttpServletResponse http = (HttpServletResponse) res;
            http.setStatus(HttpStatus.SERVICE_UNAVAILABLE.value());
            http.setContentType(MediaType.APPLICATION_JSON_VALUE);
            http.getWriter().write(
                "{\"code\":\"ADMISSION_LIMIT\",\"message\":\"too many in-flight requests\"}");
            return;
        }
        try {
            chain.doFilter(req, res);
        } finally {
            vagas.release();
        }
    }

    public long recusadas() {
        return recusadas.get();
    }

    @Component
    static class Registro {
        @org.springframework.context.annotation.Bean
        FilterRegistrationBean<AdmissionControlFilter> registrar(AdmissionControlFilter filtro) {
            FilterRegistrationBean<AdmissionControlFilter> reg = new FilterRegistrationBean<>(filtro);
            reg.addUrlPatterns("/payment");   // so o caminho de pagamento; health e actuator ficam livres
            reg.setOrder(Ordered.HIGHEST_PRECEDENCE);
            return reg;
        }
    }
}
