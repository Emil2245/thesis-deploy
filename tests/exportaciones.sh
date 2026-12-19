#!/usr/bin/env bash
# E5.5: exportaciones pesadas simultáneas (tests/load/exportaciones.js: APUs en PDF y en XLSX del
# presupuesto sembrado de 298 APUs) con Documentos en 1 y en 2 réplicas, y 5 y 10 a la vez.
# Registra la memoria de Core y Documentos (kubectl top cada 10 s y la JVM en Prometheus) y
# comprueba que no haya reinicios por OOM. Al terminar deja Documentos en 1 réplica, como la base.
# Toma los candados de turno y del clúster.
#   tests/exportaciones.sh [carpeta]   SIMULTANEAS="5 10" REPLICAS="1 2" RONDAS=3
set -uo pipefail
YO="$(realpath "$0")"
cd "$(dirname "$YO")/.." || exit 1
# shellcheck source=tests/lib/carga.sh
source tests/lib/carga.sh
con_candados "$YO" "$@"

DIR="${1:-docs/evidencias/k3d-microservicios/exportaciones}"
mkdir -p "$DIR"
rm -rf "$DIR/prometheus"
restaurar() {
  registro_parar
  "${K[@]}" scale deploy/documentos --replicas=1 >/dev/null
  "${K[@]}" rollout status deploy/documentos --timeout=300s >/dev/null
  prom_parar
}
trap restaurar EXIT

esperar_reposo 600 || { echo "La aplicación no está en reposo: no se mide." >&2; exit 1; }
cargar_clave
prom_iniciar || exit 1
registro_iniciar "$DIR/linea-de-tiempo.csv"
inicio="$(ahora)"
filas=()
for r in ${REPLICAS:-1 2}; do
  echo "== Documentos con $r réplica(s) [$SECONDS s]"
  "${K[@]}" scale deploy/documentos --replicas="$r" >/dev/null
  "${K[@]}" rollout status deploy/documentos --timeout=300s >/dev/null
  # Prometheus descubre las réplicas nuevas por DNS cada 10 s.
  sleep 30
  for n in ${SIMULTANEAS:-5 10}; do
    memoria_suficiente || exit 1
    sub="$DIR/documentos-$r-simultaneas-$n"
    mkdir -p "$sub"
    a="$(ahora)"
    correr_k6 "$sub" tests/load/exportaciones.js "SIMULTANEAS=$n" "RONDAS=${RONDAS:-3}"
    rc=$?
    b="$(ahora)"
    sleep 20
    # Memoria máxima en la ventana, según kubectl top (línea de tiempo) y según la JVM.
    mem="$(awk -F, -v a="$a" -v b="$(ahora)" 'NR > 1 && $1 >= a && $1 <= b {
      if ($10 + 0 > c) c = $10 + 0; if ($11 + 0 > d) d = $11 + 0 } END {printf "%d %d", c, d}' "$DIR/linea-de-tiempo.csv")"
    ventana=$(($(date +%s) - $(date -d "$a" +%s) + 10))
    heap="$(prom_valor "max(max_over_time(sum by (instance) (jvm_memory_used_bytes{job=\"documentos\"})[${ventana}s:10s])) / 1048576")"
    jq -n --argjson r "$r" --argjson n "$n" --argjson rc "$rc" --arg a "$a" --arg b "$b" --arg mem "$mem" --arg heap "$heap" \
      --slurpfile k "$sub/k6-resumen.json" '{
        replicas_documentos: $r, simultaneas: $n, inicio: $a, fin: $b, k6_codigo: $rc,
        peticiones: ($k[0].metrics["http_req_failed{scenario:carga}"] | .passes + .fails),
        tasa_error: $k[0].metrics["http_req_failed{scenario:carga}"].value,
        p95_ms: $k[0].metrics["http_req_duration{scenario:carga}"]["p(95)"],
        max_ms: $k[0].metrics["http_req_duration{scenario:carga}"].max,
        mem_core_max_mib: ($mem | split(" ")[0] | tonumber),
        mem_documentos_max_mib: ($mem | split(" ")[1] | tonumber),
        jvm_documentos_max_mib: (if $heap == "" then null else ($heap | tonumber | floor) end)}' >"$sub/resumen.json"
    cat "$sub/resumen.json"
    filas+=("$sub/resumen.json")
  done
done
fin="$(ahora)"
registro_parar
jq -s --argjson reinicios "$(reinicios)" '{corridas: ., reinicios: $reinicios}' "${filas[@]}" >"$DIR/resumen.json"
prom_guardar_todo "$DIR" "$inicio" "$fin"
jq '.reinicios' "$DIR/resumen.json"
