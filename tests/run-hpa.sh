#!/usr/bin/env bash
# E5.2: escalado de Core (tests/load/hpa-scaling.js: 0→40 usuarios en 1 min, 3 min, bajada en
# 1 min, y 2 lecturas extra del presupuesto de 298 APUs por iteración) contra la aplicación en
# k3d. Antes calienta la JVM de Core con carga suave que no se cuenta (5 usuarios, 90 s): con los
# pods recién desplegados el JIT compilando infla la CPU y el HPA escala con 20 usuarios; con los
# pods calientes, ni 20 ni 40 usuarios sin las lecturas extra pasan siempre del 60 %.
# Registra la línea de tiempo cada 10 s hasta que Core vuelve a 2 réplicas (el HPA espera 120 s
# de estabilización antes de bajar) y calcula los tiempos de subida y de bajada. Toma los
# candados de turno y del clúster.
#   tests/run-hpa.sh [carpeta]            (por omisión, docs/evidencias/k3d-microservicios/escalado)
#   VUS=20 LECTURAS_GRANDES=0 CALENTAR=0 tests/run-hpa.sh   perfil ligero, sin calentamiento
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
export VUS="${VUS:-40}" LECTURAS_GRANDES="${LECTURAS_GRANDES:-2}"
if [ "${CALENTAR:-1}" = 1 ]; then
  echo "== Calentamiento de la JVM de Core: 5 usuarios, 90 s, no se cuenta [$SECONDS s]"
  mkdir -p "$DIR/calentamiento"
  correr_k6 "$DIR/calentamiento" tests/load/constant.js VUS=5 DURACION=90s LECTURAS_GRANDES=0 ||
    echo "   el calentamiento terminó con código $? (no se cuenta)"
  esperar_reposo 600 || { echo "Core no volvió a 2 réplicas tras el calentamiento: no se mide." >&2; exit 1; }
  memoria_suficiente || exit 1
fi
registro_iniciar "$DIR/linea-de-tiempo.csv"
sleep 20

echo "== Carga: $VUS usuarios [$SECONDS s]"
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
jq -n --arg a "$k6_inicio" --arg b "$k6_fin" --arg c "$fin" --argjson rc "$rc" --arg vus "$VUS" --arg lg "$LECTURAS_GRANDES" --arg calentar "${CALENTAR:-1}" \
  --argjson reinicios "$(reinicios)" --arg vig "$(cat "$DIR/vigilante.txt")" \
  '{k6_inicio: $a, k6_fin: $b, registro_fin: $c, k6_codigo: $rc, vus: ($vus | tonumber), lecturas_grandes: ($lg | tonumber), jvm_calentada: ($calentar == "1"), reinicios: $reinicios, vigilante: $vig}' >"$DIR/marcas.json"
prom_guardar_todo "$DIR" "$k6_inicio" "$fin"
python3 -I tests/load/analizar.py escalado "$DIR"
python3 -I tests/plot_timeline.py "$DIR/linea-de-tiempo.csv" "$DIR/linea-de-tiempo.svg" "Escalado de Core ($VUS usuarios, JVM caliente)" "$DIR/marcas.json" || true
exit "$rc"
