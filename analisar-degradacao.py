#!/usr/bin/env python3
"""
analisar-degradacao.py — Acha "quanto tempo o sistema aguentou" a partir do CSV do k6.
Sem dependências externas (só stdlib), de propósito — mantém o kit simples.

USO: python3 analisar-degradacao.py stress-mono.csv
     python3 analisar-degradacao.py stress-mono.csv stress-dist.csv   (compara os dois)

Critério de "degradação sustentada" (ajustável nas constantes abaixo):
  janelas de 10s; degradado = taxa de erro > 50% por >= 3 janelas seguidas.
"""
import csv
import sys
from collections import defaultdict

JANELA_S = 10
LIMIAR_ERRO = 0.5
JANELAS_CONSECUTIVAS = 3

def analisar(path):
    inicio = None
    janelas = defaultdict(lambda: [0, 0])  # janela -> [total, falhas]
    with open(path, newline='') as f:
        reader = csv.DictReader(f)
        for row in reader:
            if row.get('metric_name') != 'http_reqs':
                continue
            if row.get('scenario') != 'stress':
                continue  # ignora warmup
            t = float(row['timestamp'])
            if inicio is None:
                inicio = t
            idx = int((t - inicio) // JANELA_S)
            janelas[idx][0] += 1
    # falhas: métrica separada http_req_failed (valor 1 = falhou)
    with open(path, newline='') as f:
        reader = csv.DictReader(f)
        for row in reader:
            if row.get('metric_name') != 'http_req_failed':
                continue
            if row.get('scenario') != 'stress':
                continue
            t = float(row['timestamp'])
            idx = int((t - inicio) // JANELA_S)
            if float(row.get('metric_value', 0)) >= 1:
                janelas[idx][1] += 1

    consecutivas = 0
    momento_falha = None
    for idx in sorted(janelas.keys()):
        total, falhas = janelas[idx]
        taxa = falhas / total if total else 0
        if taxa > LIMIAR_ERRO:
            consecutivas += 1
            if consecutivas >= JANELAS_CONSECUTIVAS and momento_falha is None:
                momento_falha = idx * JANELA_S - (JANELAS_CONSECUTIVAS - 1) * JANELA_S
        else:
            consecutivas = 0

    print(f"\n=== {path} ===")
    print(f"Janelas de {JANELA_S}s, limiar de erro {int(LIMIAR_ERRO*100)}%, "
          f"{JANELAS_CONSECUTIVAS} janelas seguidas para contar como degradado.")
    if momento_falha is not None:
        print(f"Degradação sustentada a partir de ~{momento_falha}s de teste.")
    else:
        print("Sistema não atingiu o critério de degradação sustentada dentro da duração testada.")
    print("Taxa de erro por janela (primeiras 20):")
    for idx in sorted(janelas.keys())[:20]:
        total, falhas = janelas[idx]
        taxa = (falhas / total * 100) if total else 0
        print(f"  t={idx*JANELA_S:>5}s  reqs={total:>5}  falhas={falhas:>5}  taxa={taxa:5.1f}%")
    return momento_falha

if __name__ == '__main__':
    if len(sys.argv) < 2:
        print(__doc__)
        sys.exit(1)
    resultados = {}
    for path in sys.argv[1:]:
        resultados[path] = analisar(path)
    if len(resultados) == 2:
        print("\n=== COMPARAÇÃO ===")
        for path, momento in resultados.items():
            print(f"{path}: {momento if momento is not None else 'não degradou'}")
