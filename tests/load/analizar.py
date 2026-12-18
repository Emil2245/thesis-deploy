#!/usr/bin/env python3
"""Resume una corrida de E5 a partir de lo que dejan los scripts en su carpeta.

  analizar.py escalado <dir>   tiempos de subida y bajada de Core (linea-de-tiempo.csv)
  analizar.py eventos <dir>    fallos de k6 agrupados por evento (eventos.csv)

Lee k6-resumen.json y k6-salida.txt (líneas «FALLO <hora> <nombre> <código>» y «SETUP-FIN <hora>»)
y escribe resumen.json. Solo biblioteca estándar."""
import csv, json, re, sys
from datetime import datetime, timezone

modo, d = sys.argv[1], sys.argv[2]


def hora(s):
    return datetime.fromisoformat(s.replace("Z", "+00:00")).astimezone(timezone.utc)


def k6():
    r = json.load(open(f"{d}/k6-resumen.json"))
    m = r["metrics"]
    def met(nombre):
        return m.get(nombre + "{scenario:carga}", m.get(nombre, {}))
    dur, fal = met("http_req_duration"), met("http_req_failed")
    salida = open(f"{d}/k6-salida.txt", encoding="utf-8", errors="replace").read()
    fallos = [(hora(a), n.strip(), int(c)) for a, n, c in re.findall(r"FALLO (\S+) (.+?) (\d+) ", salida)]
    setup = re.search(r"SETUP-FIN (\S+)", salida)
    # En el resumen exportado, cada umbral vale true si se superó (falló) y false si se cumplió.
    umbrales = {f"{k} {u}": not fallo for k, v in m.items() for u, fallo in (v.get("thresholds") or {}).items()}
    return {
        "peticiones": fal.get("passes", 0) + fal.get("fails", 0),
        "peticiones_por_s_total": round(m.get("http_reqs", {}).get("rate", 0), 2),
        "tasa_error": fal.get("value"),
        "fallos": len(fallos),
        "p95_ms": round(dur.get("p(95)", 0), 1),
        "p99_ms": round(dur.get("p(99)", 0), 1),
        "max_ms": round(dur.get("max", 0), 1),
        "vus_max": m.get("vus_max", {}).get("value"),
        "umbrales_cumplidos": umbrales,
        "inicio_carga": setup.group(1) if setup else None,
    }, fallos


def por_codigo(fallos):
    c = {}
    for _, n, s in fallos:
        c[f"{n} {s}"] = c.get(f"{n} {s}", 0) + 1
    return c


res, fallos = k6()
if modo == "escalado":
    filas = list(csv.DictReader(open(f"{d}/linea-de-tiempo.csv")))
    marcas = json.load(open(f"{d}/marcas.json"))
    ini = hora(res["inicio_carga"] or marcas["k6_inicio"])
    fin = hora(marcas["k6_fin"])
    def n(f, k):
        return int(f[k]) if f[k] not in ("", None) else 0
    primera_deseada = next((f for f in filas if hora(f["hora"]) >= ini and n(f, "deseadas_hpa") > 2), None)
    primera_lista = next((f for f in filas if hora(f["hora"]) >= ini and n(f, "listas_core") > 2), None)
    # Vuelta: primera muestra tras la carga desde la que Core queda en 2 (deseadas, del Deployment y listas).
    vuelta = None
    for f in filas:
        if hora(f["hora"]) < fin:
            continue
        en_dos = n(f, "deseadas_hpa") == 2 and n(f, "replicas_core") == 2 and n(f, "listas_core") == 2
        if en_dos and vuelta is None:
            vuelta = f
        elif not en_dos:
            vuelta = None
    seg = lambda f, base: round((hora(f["hora"]) - base).total_seconds()) if f else None
    res.update({
        "inicio_carga": ini.isoformat(), "fin_carga": fin.isoformat(),
        "replicas_max_deseadas": max(n(f, "deseadas_hpa") for f in filas),
        "replicas_max_listas": max(n(f, "listas_core") for f in filas),
        "up_prometheus_max": max(n(f, "up_core_prometheus") for f in filas),
        "cpu_hpa_max_pct": max(n(f, "cpu_hpa_pct") for f in filas),
        "s_hasta_primera_deseada": seg(primera_deseada, ini),
        "s_hasta_primera_lista": seg(primera_lista, ini),
        "s_desde_fin_hasta_2_replicas": seg(vuelta, fin),
        "mem_core_max_mib": max(n(f, "mem_core_max_mib") for f in filas),
        "mem_documentos_max_mib": max(n(f, "mem_documentos_max_mib") for f in filas),
        "muestras": len(filas),
    })
else:
    eventos = list(csv.DictReader(open(f"{d}/eventos.csv")))
    lista = []
    for i, e in enumerate(eventos):
        a = hora(e["inicio"])
        b = hora(eventos[i + 1]["inicio"]) if i + 1 < len(eventos) else datetime.max.replace(tzinfo=timezone.utc)
        dentro = [x for x in fallos if a <= x[0] < b]
        lista.append({
            "evento": e["evento"], "inicio": e["inicio"], "listo": e["listo"],
            "s_hasta_listo": round((hora(e["listo"]) - a).total_seconds()) if e["listo"] else None,
            "fallos": len(dentro),
            "s_primer_fallo": round((dentro[0][0] - a).total_seconds(), 1) if dentro else None,
            "s_ultimo_fallo": round((dentro[-1][0] - a).total_seconds(), 1) if dentro else None,
            "por_codigo": por_codigo(dentro),
        })
    antes = [x for x in fallos if eventos and x[0] < hora(eventos[0]["inicio"])]
    res.update({"eventos": lista, "fallos_antes_del_primer_evento": len(antes)})
res["fallos_por_codigo"] = por_codigo(fallos)
json.dump(res, open(f"{d}/resumen.json", "w"), indent=2, ensure_ascii=False)
print(json.dumps(res, indent=2, ensure_ascii=False))
