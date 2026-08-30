#!/usr/bin/env bash
# servidor-preparar.sh — roda no notebook SERVIDOR (o que hospeda os containers Docker).
# Sobe o ambiente limpo e imprime o IP para o notebook cliente usar.
# USO: ./servidor-preparar.sh mono|dist <dir_do_repo>
set -euo pipefail

SISTEMA="${1:?uso: servidor-preparar.sh mono|dist <dir_do_repo>}"
REPO_DIR="${2:?informe o diretório do repositório}"

# PORTA = trafego da aplicacao; MGMT = actuator, em connector proprio (02/08).
# O healthcheck NAO pode compartilhar connector com a carga: quando o max-connections
# satura, ele fica preso na backlog e o container aparece unhealthy sem estar.
case "$SISTEMA" in
  mono) PORTA=8082; MGMT=9092 ;;
  dist) PORTA=8081; MGMT=9091 ;;
  *) echo "sistema deve ser 'mono' ou 'dist'"; exit 1 ;;
esac

cd "$REPO_DIR"

echo "== [1/3] Ambiente limpo (down -v: obrigatório, o data.sql repopula) =="
docker compose down -v --remove-orphans
docker compose up -d --build

echo "== [2/3] Aguardando saúde local =="
for i in $(seq 1 60); do
  if curl -sf "http://localhost:$MGMT/actuator/health" >/dev/null 2>&1; then
    sleep 10
    break
  fi
  sleep 5
  [ "$i" -eq 60 ] && { echo "sistema não subiu"; exit 1; }
done

IP="$(hostname -I 2>/dev/null | awk '{print $1}')"
if [ -z "$IP" ]; then
  IP="$(ip -4 addr show scope global 2>/dev/null | grep -oP '(?<=inet\s)\d+(\.\d+){3}' | head -1)"
fi

echo "== [3/3] Pronto =="
echo "sistema: $SISTEMA"
echo "porta da aplicacao (carga): $PORTA"
echo "porta do actuator (health): $MGMT"
echo "IP deste servidor: ${IP:-NÃO DETECTADO — rode 'ip addr' manualmente}"
echo ""
echo "-> Teste de conectividade manual a partir do notebook cliente ANTES de qualquer carga:"
echo "   curl http://${IP:-<IP>}:$MGMT/actuator/health"
echo ""
echo "-> No notebook cliente, copie k6-baseline.js, k6-stress.js e cliente-carga.sh, depois rode:"
echo "   ./cliente-carga.sh $SISTEMA ${IP:-<IP>} stress 1000 15m <rotulo>"
echo ""
echo "-> Quando a carga terminar, volte a este notebook e rode:"
echo "   ./servidor-coletar.sh $SISTEMA $REPO_DIR <mesmo_rotulo>"
