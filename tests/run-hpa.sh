#!/usr/bin/env bash
# E5.2: escalado de Core con el perfil de referencia (tests/load/hpa-scaling.js: 0→20 usuarios en
# 1 min, 3 min, bajada en 1 min) contra la aplicación en k3d. Registra la línea de tiempo cada
# 10 s hasta que Core vuelve a 2 réplicas (el HPA espera 120 s de estabilización antes de bajar)
# y calcula los tiempos de subida y de bajada. Toma los candados de turno y del clúster.
#   tests/run-hpa.sh [carpeta]            (por omisión, docs/evidencias/k3d-microservicios/escalado)
#   VUS=30 tests/run-hpa.sh ...            más usuarios si con 20 el HPA no escala
set -uo pipefail
YO="$(realpath "$0")"
cd "$(dirname "$YO")/.." || exit 1
# shellcheck source=tests/lib/carga.sh
source tests/lib/carga.sh
con_candados "$YO" "$@"

DIR="${1:-docs/evidencias/k3d-microservicios/escalado}"
mkdir -p "$DIR"
rm -rf "$DIR/prometheus"
trap 'registro_parar; prom_parar' EXIT

echo "== Reposo previo: Core en 2 réplicas [$SECONDS s]"
esperar_reposo 600 || { echo "Core no está en reposo (2 réplicas): no se mide." >&2; exit 1; }
memoria_suficiente || exit 1
cargar_clave
prom_iniciar || exit 1
registro_iniciar "$DIR/linea-de-tiempo.csv"
sleep 20

echo "== Carga: ${VUS:-20} usuarios [$SECONDS s]"
k6_inicio="$(ahora)"
correr_k6 "$DIR" tests/load/hpa-scaling.js
rc=$?
k6_fin="$(ahora)"
echo "   k6 terminó con código $rc [$SECONDS s]"

echo "== Esperando a que Core vuelva a 2 réplicas [$SECONDS s]"
esperar_reposo 900 || echo "   Core no volvió a 2 réplicas en 15 min"
sleep 20
registro_parar
fin="$(ahora)"
jq -n --arg a "$k6_inicio" --arg b "$k6_fin" --arg c "$fin" --argjson rc "$rc" --arg vus "${VUS:-20}" \
  --argjson reinicios "$(reinicios)" --arg vig "$(cat "$DIR/vigilante.txt")" \
  '{k6_inicio: $a, k6_fin: $b, registro_fin: $c, k6_codigo: $rc, vus: ($vus | tonumber), reinicios: $reinicios, vigilante: $vig}' >"$DIR/marcas.json"
prom_guardar_todo "$DIR" "$k6_inicio" "$fin"
python3 -I tests/load/analizar.py escalado "$DIR"
python3 -I tests/plot_timeline.py "$DIR/linea-de-tiempo.csv" "$DIR/linea-de-tiempo.svg" "Escalado de Core (${VUS:-20} usuarios)" "$DIR/marcas.json" || true
exit "$rc"
