# Runbook — como rodar o Hydra Pay

Dois caminhos. O **modo simples** sobe o sistema numa máquina só e serve para ver o motor
funcionando. O **modo de medição** usa duas máquinas e é o que produz número comparável —
se a intenção for reproduzir os resultados do trabalho, é esse.

---

## Pré-requisitos

- Docker com `docker compose` (v2).
- JDK 21+ e Maven, se for compilar fora do container (o build acontece dentro do
  `Dockerfile`, então não é obrigatório).
- Para o modo de medição: [k6](https://k6.io) na máquina cliente, ou Podman/Docker para
  rodar o k6 em container (`comandos/cliente-run-k6.sh`).
- `psql` na máquina servidora, para os gates contábeis.

A primeira subida compila os JARs e popula 50.000 contas. Leva alguns minutos.

---

## Modo simples — uma máquina

### Subir

```bash
cd hydra-pay-monolith        # ou hydra-pay-distributed
docker compose up -d --build
```

Espere os healthchecks. No distribuído são seis containers e o `notification` é o último a
estabilizar:

```bash
docker compose ps
curl -s localhost:9092/actuator/health   # monolito   (dist: 9091)
```

> O actuator fica num connector próprio (9092 / 9091), separado da porta de tráfego
> (8082 / 8081). Isso é proposital: quando o teto de conexões satura, um healthcheck que
> dividisse connector com a carga ficaria preso na backlog e o container apareceria
> `unhealthy` sem estar.

### Um pagamento

```bash
curl -i -X POST localhost:8082/payment \
  -H 'Content-Type: application/json' \
  -H "Idempotency-Key: $(uuidgen)" \
  -d '{"debitAccountId":"00000001-1111-1111-1111-111111111111",
       "creditAccountId":"00000002-1111-1111-1111-111111111111",
       "amount":"10.00","currency":"BRL"}'
```

`201` no monolito (já liquidado); `202` no distribuído, porta 8081 (aceito, liquida em
seguida). O arquivo `payment.http` tem os mesmos exemplos para clientes REST de IDE.

Repita **com a mesma `Idempotency-Key`**: o segundo envio não move dinheiro de novo. É o
mecanismo de idempotência — no monolito via constraint `UNIQUE`, no distribuído via Redis
com fallback no banco.

### Conferir a contabilidade

```bash
docker compose exec -T postgres psql -U hydra -d hydra_monolith < ../check-contabil.sql
```

(no distribuído: `-d hydra_distributed`). A soma dos saldos tem de dar exatamente
`5.000.000.000,00` sobre 50.000 contas. As demais consultas procuram chave duplicada e
conta com partida dobrada divergente — ambas devem voltar vazias.

### Derrubar

```bash
docker compose down -v --remove-orphans
```

> **O `-v` destrói o volume do Postgres.** Antes de rodá-lo depois de um teste, colete os
> dados: o estado contábil não é recuperável. Por outro lado, **antes** de cada medição ele
> é obrigatório — sem volume limpo, o `data.sql` não repopula e o estado do run anterior
> contamina o próximo.

---

## Modo de medição — duas máquinas

O gerador de carga fica **fora** da máquina sob teste. Não é preciosismo: com o k6 no mesmo
host, ele escalou a 6.000 conexões virtuais disputando CPU com os próprios containers que
estava medindo, e penalizou justamente o cenário que já estava perdendo. A comparação ficou
inutilizável.

```
   máquina SERVIDORA                       máquina CLIENTE
   containers Docker      <--- cabo --->   k6
   10.0.0.1                                10.0.0.2
```

Use **cabo**, não Wi-Fi. Rede sem fio com power save ligado chegou a dar RTT p90 de 68 ms
contra 2,5 ms de tempo de serviço — o meio de transporte virou a variável dominante.

### Preparar

**Servidora** — libere as portas da aplicação e do actuator no firewall (8081/8082 e
9091/9092), depois:

```bash
./servidor-preparar.sh dist $PWD/hydra-pay-distributed
```

Ele faz `down -v`, `up --build`, espera a saúde e imprime o IP para o cliente.

**Cliente** — copie para um diretório só dele:

```
cliente-carga.sh   k6-stress.js   k6-baseline.js   k6-utils-1.4.0.js
comandos/cliente-run-k6.sh        (se for rodar o k6 em container)
```

Confirme que alcança a servidora **antes** de gerar carga:

```bash
curl http://10.0.0.1:9091/actuator/health
```

Se falhar aqui, é firewall ou IP — não é defeito do sistema sob teste.

### Coletores (na servidora, antes da carga)

```bash
RUN=runs/meu-run-servidor; mkdir -p "$RUN"

systemd-run --user --unit=hp-mon --collect \
  $PWD/monitor-dist.sh $PWD/$RUN                      # ou monitor-mono.sh

systemd-run --user --unit=hp-app --collect \
  $PWD/coletar-app-metrics.sh $PWD/$RUN \
  $PWD/hydra-pay-distributed "gateway ledger"          # mono: "app"
```

> Use `systemd-run --user`, não `&`. Lançados de dentro de um terminal de editor, os
> coletores herdam o cgroup do editor e **morrem junto com ele** — perdendo a série
> temporal no meio do run.

### Carga (no cliente)

```bash
NO_CSV=1 DASHBOARD=0 PROFILE=realista \
REPLAY_RATIO=0.05 REPLAY_AGE=300 VALOR_MODO=variado REJEITA_RATIO=0.03 \
./cliente-carga.sh dist 10.0.0.1 stress 1000 15m meu-run
```

Os parâmetros acima são os da bateria final. `PROFILE=uniforme` (o default) dá carga
homogênea com chaves sempre novas; `realista` liga hot wallet, reenvio da mesma chave e
recusa por saldo — ver `EXPERIMENTO-CARGA-REALISTA.md`.

### Fechar o run (na servidora)

**No distribuído, espere drenar.** A carga acabar não significa o trabalho acabar: o
`ledger` continua liquidando o que está na fila. Feche o run só quando a fila estiver em
zero **e** a contagem de `transactions` parar de subir. Sem isso, o distribuído é medido com
o trabalho pela metade.

```bash
./coletar-pos-drenagem.sh runs/meu-run-servidor dist
systemctl --user stop hp-mon hp-app
systemctl --user list-units 'hp-*' --no-legend    # confira que pararam mesmo
./servidor-coletar.sh dist $PWD/hydra-pay-distributed meu-run
```

Depois junte o diretório `-cliente` (que ficou na máquina cliente) ao `-servidor`.

### Um run só vale se

- zero restart e zero `OutOfMemoryError` nos logs;
- falha real < 1% (no perfil realista o gate é `outcome_falha`, **não** `http_req_failed` —
  uma recusa por saldo insuficiente é comportamento correto, não falha);
- `dropped_iterations` = 0, ou explicado;
- `sum(balance)` exatamente `5.000.000.000,00`, zero duplicatas, zero contas divergentes.

Falhou qualquer um: run inválido. Registre o motivo e não use o número.

---

## Armadilhas que já custaram medição

Cada uma destas apagou ou distorceu dados reais neste projeto.

**`--out csv` acima de 400 rps contamina a própria medição.** O k6 escreveu 204 MB durante o
run; a falha caiu de 2,30% para 0,00% só removendo o output, com o sistema idêntico. Use
`NO_CSV=1`. O custo é perder a curva temporal — sem CSV não dá para rodar
`analisar-degradacao.py`.

**O painel web do k6 engole o resumo final.** Com `DASHBOARD=1` e um navegador **conectado**
no instante em que o teste termina, o k6 não encerra: a conexão viva no stream de eventos
segura o servidor do painel de pé, e o `handleSummary()` nunca roda. Matar o processo para
destravar perde o `resultado-stress.json` inteiro — todas as métricas customizadas. Pode
assistir ao vivo, mas feche a aba antes do fim. Em run sério, `DASHBOARD=0`.

**Hibernar o host degrada o clock e não volta sozinho.** Depois de suspender/hibernar, a
vazão caiu de 26% a 35%; o firmware reaplica um perfil conservador ao retomar e só um
**reboot** restaura. Reinicie a máquina antes de uma bateria.

**`tabelas.txt` não é o estado final.** Ele amostra durante o run e para antes de a drenagem
terminar. Pior: se o coletor sobreviver ao fim do run, o arquivo fica contaminado com o
estado dos runs seguintes. O número final está em `pos-drenagem.txt`, e só ali.

**`TARGET_BASE_URL` sempre explícito.** Runs históricos foram descartados por rótulo trocado
entre 8081 e 8082 — mediu-se um sistema achando que era o outro.

**Nunca mude um sistema sem a mudança equivalente no outro.** Assimetria não intencional
destrói a comparação, que é a única coisa que o experimento produz.

---

## Análise

```bash
python3 analisar-degradacao.py runs/meu-run-cliente/stress-dist.csv
```

Acha o momento de degradação sustentada. Exige um CSV do k6 — ou seja, um run com
`NO_CSV=0`, com a ressalva de contaminação acima. Serve para diagnosticar, não para o número
publicado.

Para entender o que cada arquivo de evidência contém, ver `runs/LEIA-ME.md`. Para o
protocolo completo e os critérios de validade, `docs/PROTOCOLO-EXPERIMENTAL.md`.
