#!/usr/bin/env bash
# Uso: ./run-k6.sh <nome-do-arquivo-de-teste.js>
#
# Roda o script k6 informado (dentro de ./scripts) em container rootless,
# com volumes escopados, UID mapeado (--userns=keep-id), imagem pinada
# por digest e hardening adicional. Resultado JSON vai para ./results.

set -euo pipefail

# Pinado no momento do provisionamento (FASE 1 do setup) - nao usa
# ":latest" para evitar que o conteudo da imagem mude silenciosamente
# entre execucoes (risco de supply chain / reprodutibilidade do teste).
K6_IMAGE="docker.io/grafana/k6@sha256:5221b620a4f874faff6e32ba597aa667c058391fe4898b1c6f6377f062c6cdec"

TEST_FILE="${1:?Uso: ./run-k6.sh <arquivo-de-teste.js>}"
BASE_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
TIMESTAMP="$(date +%Y%m%d-%H%M%S)"

# Ajustado para cargas de ate ~1000 RPS sustentado, maquina 16GB/Core
# Ultra 5:
# - --network=host: evita gargalo do slirp4netns/pasta (rede user-mode do
#   rootless), que pode virar o teto real da carga antes do sistema sob
#   teste. Trade-off assumido conscientemente: maquina cliente dedicada,
#   isolada na FASE 2 do setup (sem wifi, firewall restrito a origem
#   unica), so trafego de saida durante o teste.
# - --ulimit nofile: evita esgotamento de file descriptors/portas
#   efemeras em alto volume de conexoes.
# - --cap-drop=all / --security-opt=no-new-privileges / --pids-limit:
#   hardening adicional de baixo custo, reduz superficie mesmo dentro do
#   container.
# - --cpus / --memory: dimensionado para 16GB RAM / Core Ultra 5, deixando
#   margem para o host, SELinux e SSH. Ajuste
#   --cpuset-cpus para fixar em P-cores se quiser reduzir jitter de
#   scheduling nas medicoes de latencia (rode `lscpu -e` para identificar
#   quais IDs de core sao P-cores).
podman run --rm \
    --userns=keep-id \
    --network=host \
    --ulimit nofile=65536:65536 \
    --cap-drop=all \
    --security-opt=no-new-privileges \
    --pids-limit=512 \
    --cpus=6 \
    --memory=3g \
    -v "${BASE_DIR}/scripts:/scripts:Z" \
    -v "${BASE_DIR}/results:/results:Z" \
    "${K6_IMAGE}" run \
    --out "json=/results/${TEST_FILE%.js}-${TIMESTAMP}.json" \
    "/scripts/${TEST_FILE}"

echo "Resultado salvo em ${BASE_DIR}/results/${TEST_FILE%.js}-${TIMESTAMP}.json"
