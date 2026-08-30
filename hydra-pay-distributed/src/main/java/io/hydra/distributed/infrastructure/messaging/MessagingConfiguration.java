package io.hydra.distributed.infrastructure.messaging;

import org.springframework.amqp.core.Queue;
import org.springframework.amqp.rabbit.connection.ConnectionFactory;
import org.springframework.amqp.rabbit.core.RabbitTemplate;
import org.springframework.amqp.support.converter.Jackson2JsonMessageConverter;
import org.springframework.context.annotation.Bean;
import org.springframework.context.annotation.Configuration;
import org.springframework.beans.factory.annotation.Value;

import java.util.HashMap;
import java.util.Map;

@Configuration
public class MessagingConfiguration {

    // Limite de backlog na fila de comandos: quando os 'ready' passam de
    // x-max-length, o broker devolve nack ao publicador (overflow reject-publish)
    // em vez de aceitar indefinidamente. O gateway traduz esse nack em 503, e o
    // cliente descobre a sobrecarga em milissegundos em vez de esperar 30 s.
    //
    // ATENCAO ao que este limite NAO resolve: x-max-length conta apenas mensagens
    // 'ready'. As 'unacked' (entregues ao ledger, aguardando ack) nao entram na
    // conta e sao justamente as que ficam presas na RAM do broker. No run de
    // 16/08 19:02 o mem_alarm disparou com a fila em ~1.800 mensagens, TODAS
    // unacked — este limite nao teria evitado aquele alarme. Ele e rede de
    // seguranca contra o backlog descontrolado (o run das 17:39 chegou a 81.454),
    // nao cura do pico de memoria. Para esse pico o lever e o prefetch.
    //
    // 20.000 = ~4x o pico de 'ready' observado em operacao saudavel (5.325).
    @Bean
    public Queue paymentCommandsQueue(
            @Value("${hydra.queues.payment-commands}") String queueName,
            @Value("${hydra.queues.payment-commands-max-length:20000}") int maxLength) {
        Map<String, Object> args = new HashMap<>();
        args.put("x-max-length", maxLength);
        args.put("x-overflow", "reject-publish");
        return new Queue(queueName, true, false, false, args);
    }

    // A fila de notificacoes NAO leva limite de proposito: quem publica nela e o
    // listener do ledger. Um nack ali viraria excecao dentro do listener, a
    // mensagem de comando voltaria para a fila e entraria em loop de reentrega.
    @Bean
    public Queue paymentNotificationsQueue(@Value("${hydra.queues.payment-notifications}") String queueName) {
        return new Queue(queueName, true);
    }

    @Bean
    public Jackson2JsonMessageConverter jackson2JsonMessageConverter() {
        return new Jackson2JsonMessageConverter();
    }

    @Bean
    public RabbitTemplate rabbitTemplate(ConnectionFactory connectionFactory, Jackson2JsonMessageConverter converter) {
        RabbitTemplate template = new RabbitTemplate(connectionFactory);
        template.setMessageConverter(converter);
        // Publica numa conexao separada da que consome. O ledger consome de
        // payment-commands e publica em payment-notifications; com uma unica
        // conexao para os dois papeis, o alarme de memoria do broker bloqueia a
        // conexao inteira e o consumidor para de entregar e de dar ack junto.
        // Observado em 16/08 a RATE=1000: mem_alarm=true, as 3 conexoes blocked,
        // ledger a 0,1% de CPU com 11.245 mensagens prontas na fila.
        // CachingConnectionFactory cria a connection factory de publicacao
        // sozinha; se nao houver, o RabbitTemplate volta a usar a conexao
        // normal, entao a mudanca e segura.
        template.setUsePublisherConnection(true);
        return template;
    }
}
