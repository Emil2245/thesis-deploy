#!/usr/bin/env python3
"""Gráfico SVG de la línea de tiempo de E5 (tests/record-timeline.sh), sin dependencias.
Panel superior: réplicas de Core (deseadas por el HPA, listas y en UP en Prometheus) y réplicas
listas de Documentos y web. Panel inferior: CPU de Core según el HPA, con el objetivo de 60 %.
Marca el inicio y el fin de la carga (marcas.json) y los eventos (eventos.csv), si se dan.
  plot_timeline.py <linea-de-tiempo.csv> <salida.svg> [título] [marcas.json] [eventos.csv]"""
import csv, json, sys
from datetime import datetime, timezone
from html import escape

def t(s): return datetime.fromisoformat(s.replace("Z", "+00:00")).timestamp()
def v(x): return float(x) if x not in ("", None) else None

src, out = sys.argv[1], sys.argv[2]
titulo = sys.argv[3] if len(sys.argv) > 3 else "Línea de tiempo"
filas = list(csv.DictReader(open(src)))
t0 = t(filas[0]["hora"]); t1 = t(filas[-1]["hora"])
W, H, L, R, T, G = 1000, 560, 60, 210, 40, 40
ph = (H - T - 3 * G) / 2
def x(ts): return L + (ts - t0) / max(t1 - t0, 1) * (W - L - R)

partes = [f'<svg xmlns="http://www.w3.org/2000/svg" width="{W}" height="{H}" font-family="sans-serif" font-size="12">',
          f'<rect width="{W}" height="{H}" fill="white"/>',
          f'<text x="{L}" y="22" font-size="15" font-weight="bold">{escape(titulo)} (hora UTC)</text>']

def panel(y0, ymax, series, etiqueta, ref=None):
    y = lambda val: y0 + ph - val / ymax * ph
    partes.append(f'<rect x="{L}" y="{y0}" width="{W - L - R}" height="{ph}" fill="none" stroke="#999"/>')
    paso = max(1, round(ymax / 5)) if ymax <= 10 else round(ymax / 5, -1)
    k = 0
    while k <= ymax:
        partes.append(f'<line x1="{L}" x2="{W - R}" y1="{y(k):.1f}" y2="{y(k):.1f}" stroke="#eee"/>'
                      f'<text x="{L - 6}" y="{y(k) + 4:.1f}" text-anchor="end">{k:g}</text>')
        k += paso
    partes.append(f'<text x="14" y="{y0 + ph / 2}" transform="rotate(-90 14 {y0 + ph / 2})" text-anchor="middle">{escape(etiqueta)}</text>')
    if ref is not None:
        partes.append(f'<line x1="{L}" x2="{W - R}" y1="{y(ref):.1f}" y2="{y(ref):.1f}" stroke="#c00" stroke-dasharray="5,4"/>'
                      f'<text x="{W - R + 6}" y="{y(ref) + 4:.1f}" fill="#c00">objetivo {ref:g} %</text>')
    for i, (col, nombre, color, desp) in enumerate(series):
        pts = [(x(t(f["hora"])), y(v(f[col]) + desp)) for f in filas if v(f[col]) is not None]
        if pts:
            partes.append(f'<polyline fill="none" stroke="{color}" stroke-width="2" points="' +
                          " ".join(f"{a:.1f},{b:.1f}" for a, b in pts) + '"/>')
        partes.append(f'<line x1="{W - R + 6}" x2="{W - R + 26}" y1="{y0 + 14 + 18 * i}" y2="{y0 + 14 + 18 * i}" stroke="{color}" stroke-width="2"/>'
                      f'<text x="{W - R + 30}" y="{y0 + 18 + 18 * i}">{escape(nombre)}</text>')

maxrep = max(max(v(f[c]) or 0 for f in filas) for c in ("deseadas_hpa", "listas_core", "up_core_prometheus")) + 1
# Pequeños desplazamientos para que las líneas iguales no se tapen.
panel(T + G, maxrep, [("deseadas_hpa", "Core deseadas (HPA)", "#1f77b4", 0.06), ("listas_core", "Core listas", "#2ca02c", 0),
                      ("up_core_prometheus", "Core UP (Prometheus)", "#ff7f0e", -0.06),
                      ("listas_documentos", "Documentos listas", "#9467bd", 0.03), ("listas_web", "web listas", "#8c564b", -0.03)], "réplicas")
maxcpu = max(100, max(v(f["cpu_hpa_pct"]) or 0 for f in filas) * 1.1)
panel(T + 2 * G + ph, maxcpu, [("cpu_hpa_pct", "CPU Core (HPA, % request)", "#d62728", 0)], "% CPU", ref=60)

def marca(ts, texto, color):
    if t0 <= ts <= t1:
        partes.append(f'<line x1="{x(ts):.1f}" x2="{x(ts):.1f}" y1="{T + G}" y2="{H - G}" stroke="{color}" stroke-dasharray="3,3"/>'
                      f'<text x="{x(ts) + 3:.1f}" y="{T + G - 4}" fill="{color}" font-size="10">{escape(texto)}</text>')
if len(sys.argv) > 4:
    m = json.load(open(sys.argv[4]))
    marca(t(m["k6_inicio"]), "inicio k6", "#555")
    marca(t(m["k6_fin"]), "fin k6", "#555")
if len(sys.argv) > 5:
    for e in csv.DictReader(open(sys.argv[5])):
        marca(t(e["inicio"]), e["evento"].replace("borrar-pod-", "borra ").replace("rollout-", "rollout "), "#c00")
for k in range(0, int(t1 - t0) + 1, 60):
    partes.append(f'<text x="{x(t0 + k):.1f}" y="{H - G + 16}" text-anchor="middle" font-size="10">'
                  f'{datetime.fromtimestamp(t0 + k, timezone.utc).strftime("%H:%M")}</text>')
partes.append("</svg>")
open(out, "w").write("\n".join(partes))
print("gráfico:", out)
