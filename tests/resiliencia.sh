#!/usr/bin/env bash
# E5.3 y E5.4: con carga constante (tests/load/constant.js, 20 usuarios), provoca un evento cada
# vez y mide los fallos que ve k6 y el tiempo hasta que el servicio vuelve a estar listo.
#   tests/resiliencia.sh caidas [carpeta]           borra un pod de Core, luego el de Documentos y
#                                                   luego el de web
#   tests/resiliencia.sh actualizaciones [carpeta]  rollout restart de Core y luego de Documentos
# No cambia el número de réplicas: Documentos y web tienen 1, y sus caídas se miden tal cual.
# Toma los candados de turno y del clúster.
set -uo pipefail
YO="$(realpath "$0")"
cd "$(dirname "$YO")/.." || exit 1
# shellcheck source=tests/lib/carga.sh
source tests/lib/carga.sh
con_candados "$YO" "$@"

MODO="${1:-}"
case "$MODO" in
  caidas) EVENTOS=(borrar-pod-core borrar-pod-documentos borrar-pod-web) ;;
  actualizaciones) EVENTOS=(rollout-core rollout-documentos) ;;
  *) echo "Uso: $0 caidas|actualizaciones [carpeta]" >&2; exit 2 ;;
esac
DIR="${2:-docs/evidencias/k3d-microservicios/$MODO}"
PAUSA=45 # segundos de observación tras cada recuperación
mkdir -p "$DIR"
rm -rf "$DIR/prometheus"
trap 'registro_parar; prom_parar' EXIT

listos() { # servicio -> nombres de pods listos, uno por línea
  "${K[@]}" get pods -l "app.kubernetes.io/name=$1" -o json | jq -r '.items[] | select(.metadata.deletionTimestamp == null)
    | select(any(.status.conditions[]?; .type == "Ready" and .status == "True")) | .metadata.name' | sort
}
# Espera a que haya un pod listo que no estuviera antes del evento: la recuperación.
esperar_nuevo() { # servicio, pods anteriores, segundos máximos
  local fin=$((SECONDS + $3))
  while [ "$SECONDS" -lt "$fin" ]; do
    grep -q . < <(comm -13 <(echo "$2") <(listos "$1")) && return 0
    sleep 1
  done
  return 1
}

echo "== Reposo previo [$SECONDS s]"
esperar_reposo 600 || { echo "La aplicación no está en reposo: no se mide." >&2; exit 1; }
memoria_suficiente || exit 1
cargar_clave
prom_iniciar || exit 1
registro_iniciar "$DIR/linea-de-tiempo.csv"

echo "== Carga constante y eventos ($MODO) [$SECONDS s]"
k6_inicio="$(ahora)"
correr_k6 "$DIR" tests/load/constant.js "DURACION=${DURACION:-7m}" &
PID_K6=$!
until grep -q SETUP-FIN "$DIR/k6-salida.txt" 2>/dev/null; do
  kill -0 "$PID_K6" 2>/dev/null || { echo "k6 terminó antes de empezar la carga." >&2; exit 1; }
  sleep 1
done
sleep 60
echo "evento,inicio,listo" >"$DIR/eventos.csv"
for ev in "${EVENTOS[@]}"; do
  svc="${ev##*-}"
  antes="$(listos "$svc")"
  inicio="$(ahora)"
  case "$ev" in
    borrar-pod-*)
      pod="$(head -1 <<<"$antes")"
      echo "   $inicio borro $pod"
      "${K[@]}" delete pod "$pod" --wait=false >/dev/null
      esperar_nuevo "$svc" "$antes" 300 && listo="$(ahora)" || listo=""
      ;;
    rollout-*)
      echo "   $inicio rollout restart de $svc"
      "${K[@]}" rollout restart "deploy/$svc" >/dev/null
      "${K[@]}" rollout status "deploy/$svc" --timeout=600s >/dev/null && listo="$(ahora)" || listo=""
      ;;
  esac
  echo "   listo: ${listo:-NO}"
  echo "$ev,$inicio,$listo" >>"$DIR/eventos.csv"
  sleep "$PAUSA"
done
echo "fin-de-eventos,$(ahora)," >>"$DIR/eventos.csv"
wait "$PID_K6"
rc=$?
k6_fin="$(ahora)"
echo "   k6 terminó con código $rc [$SECONDS s]"
esperar_reposo 900 || echo "   La aplicación no volvió al reposo en 15 min"
registro_parar
fin="$(ahora)"
jq -n --arg a "$k6_inicio" --arg b "$k6_fin" --arg c "$fin" --argjson rc "$rc" --argjson reinicios "$(reinicios)" \
  --arg vig "$(cat "$DIR/vigilante.txt")" \
  '{k6_inicio: $a, k6_fin: $b, registro_fin: $c, k6_codigo: $rc, reinicios: $reinicios, vigilante: $vig}' >"$DIR/marcas.json"
prom_guardar_todo "$DIR" "$k6_inicio" "$fin"
python3 -I tests/load/analizar.py eventos "$DIR"
python3 -I tests/plot_timeline.py "$DIR/linea-de-tiempo.csv" "$DIR/linea-de-tiempo.svg" "Resiliencia: $MODO" "$DIR/marcas.json" "$DIR/eventos.csv" || true
exit 0
