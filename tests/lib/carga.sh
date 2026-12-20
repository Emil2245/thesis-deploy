# Funciones comunes de las pruebas de carga de E5 (tests/run-hpa.sh, tests/resiliencia.sh y
# tests/exportaciones.sh). Se cargan con «source»; no se ejecuta sola.
#
# Protección de la laptop, que también usa el autor:
#   - cada prueba corre con el candado de turno (nada de Gradle, Vitest ni docker build a la vez) y
#     el exclusivo del clúster;
#   - antes de cada corrida exige MemAvailable >= 6 GB y swap usado <= 50 % (espera hasta 10 min);
#   - k6 corre con nice -n 19 y un vigilante lo detiene si MemAvailable baja de 3 GB.
# shellcheck shell=bash

export PATH="$HOME/.local/bin:$PATH" KUBECONFIG="$HOME/.kube/config"
K=(kubectl --context "${CONTEXTO:-k3d-propuestas}" -n "${NAMESPACE:-propuestas}")
APP="${APP:-http://propuestas.localhost:${PUERTO:-8090}}"
export APP
CANDADO_TURNO=/tmp/claude-1000/e1/turno.lock
CANDADO_CLUSTER=/tmp/claude-1000/e4/cluster.lock
MEM_MINIMA_KB=$((6 * 1024 * 1024))
MEM_ABORTO_KB=$((3 * 1024 * 1024))
PF_PROM=""
PROM=""
PID_REGISTRO=""

# Vuelve a lanzar el script que lo llama con los dos candados tomados (una sola vez).
con_candados() { # "$0" "$@"
  if [ -z "${CARGA_CON_CANDADOS:-}" ]; then
    mkdir -p "$(dirname "$CANDADO_TURNO")" "$(dirname "$CANDADO_CLUSTER")"
    echo "Esperando los candados de turno y del clúster..."
    exec env CARGA_CON_CANDADOS=1 flock "$CANDADO_TURNO" flock "$CANDADO_CLUSTER" "$@"
  fi
}

ahora() { date -u +%Y-%m-%dT%H:%M:%SZ; }
mem_disponible_kb() { awk '/^MemAvailable:/ {print $2}' /proc/meminfo; }
swap_usado_pct() { awk '/^SwapTotal:/ {t=$2} /^SwapFree:/ {f=$2} END {print (t > 0 ? int((t - f) * 100 / t) : 0)}' /proc/meminfo; }

# Espera hasta 10 min a que haya memoria; si no la hay, sale sin forzar la corrida.
memoria_suficiente() {
  for _ in $(seq 20); do
    if [ "$(mem_disponible_kb)" -ge "$MEM_MINIMA_KB" ] && [ "$(swap_usado_pct)" -le 50 ]; then
      echo "Memoria: $(($(mem_disponible_kb) / 1024)) MiB disponibles, swap usado $(swap_usado_pct) %"
      return 0
    fi
    echo "Memoria insuficiente ($(($(mem_disponible_kb) / 1024)) MiB, swap $(swap_usado_pct) %): espero 30 s"
    sleep 30
  done
  echo "Sin memoria suficiente tras 10 min: no se corre." >&2
  return 1
}

# Clave de la cuenta sembrada john, leída del Secret core; solo vive en el entorno de k6.
cargar_clave() {
  CLAVE_CARGA="$("${K[@]}" get secret core -o jsonpath='{.data.SEED_JOHN_PASSWORD}' | base64 -d)"
  [ -n "$CLAVE_CARGA" ] || { echo "No se pudo leer SEED_JOHN_PASSWORD del Secret core." >&2; exit 1; }
  export CLAVE_CARGA
}

prom_iniciar() {
  local p
  p=$((20000 + RANDOM % 20000))
  "${K[@]}" port-forward svc/prometheus "$p:9090" >/dev/null 2>&1 &
  PF_PROM=$!
  PROM="http://127.0.0.1:$p"
  for _ in $(seq 30); do curl -sf "$PROM/-/ready" >/dev/null && return 0; sleep 1; done
  echo "Prometheus no responde por el port-forward." >&2
  return 1
}
prom_parar() { [ -n "$PF_PROM" ] && kill "$PF_PROM" 2>/dev/null; PF_PROM=""; }
prom_valor() { # consulta instantánea -> primer valor o vacío
  curl -s "$PROM/api/v1/query" --data-urlencode "query=$1" | jq -r '.data.result[0].value[1] // empty' 2>/dev/null
}
# Guarda las series de una consulta entre dos instantes y la anota en consultas.txt.
prom_guardar() { # dir, nombre, consulta, inicio, fin
  mkdir -p "$1/prometheus"
  printf '%s\t%s\n' "$2" "$3" >>"$1/prometheus/consultas.txt"
  curl -s "$PROM/api/v1/query_range" --data-urlencode "query=$3" --data-urlencode "start=$4" \
    --data-urlencode "end=$5" --data-urlencode step=10 | jq -c . >"$1/prometheus/$2.json"
}
# Las consultas que se guardan en cada corrida.
prom_guardar_todo() { # dir, inicio, fin
  prom_guardar "$1" core-up 'count(up{job="core"} == 1)' "$2" "$3"
  prom_guardar "$1" documentos-up 'count(up{job="documentos"} == 1)' "$2" "$3"
  prom_guardar "$1" peticiones-por-s 'sum by (job) (rate(http_server_requests_seconds_count[1m]))' "$2" "$3"
  prom_guardar "$1" peticiones-por-replica 'sum by (job, instance) (rate(http_server_requests_seconds_count[1m]))' "$2" "$3"
  prom_guardar "$1" errores-5xx-por-s 'sum by (job) (rate(http_server_requests_seconds_count{status=~"5.."}[1m]))' "$2" "$3"
  prom_guardar "$1" p95-servidor 'histogram_quantile(0.95, sum by (job, le) (rate(http_server_requests_seconds_bucket[1m])))' "$2" "$3"
  prom_guardar "$1" cpu-proceso 'max by (job, instance) (process_cpu_usage)' "$2" "$3"
  prom_guardar "$1" memoria-jvm 'sum by (job, instance) (jvm_memory_used_bytes)' "$2" "$3"
  prom_guardar "$1" heap-jvm 'sum by (job, instance) (jvm_memory_used_bytes{area="heap"})' "$2" "$3"
}

# Detiene k6 si la memoria disponible baja de 3 GB; deja constancia en vigilante.txt.
vigilar() { # pid de k6, dir
  local minimo=999999999 m
  while kill -0 "$1" 2>/dev/null; do
    m="$(mem_disponible_kb)"
    [ "$m" -lt "$minimo" ] && minimo="$m"
    if [ "$m" -lt "$MEM_ABORTO_KB" ]; then
      echo "$(ahora) ABORTADA: MemAvailable $((m / 1024)) MiB < 3072 MiB" >>"$2/vigilante.txt"
      kill -INT "$1" 2>/dev/null; sleep 10; kill -KILL "$1" 2>/dev/null
      break
    fi
    sleep 2
  done
  echo "MemAvailable mínima durante la corrida: $((minimo / 1024)) MiB" >>"$2/vigilante.txt"
}

# k6 con prioridad mínima y su vigilante. Deja k6-resumen.json y k6-salida.txt en el dir.
correr_k6() { # dir, script, [VAR=valor ...] -> código de salida de k6
  local dir="$1" script="$2" pid rc
  shift 2
  : >"$dir/vigilante.txt"
  env "$@" nice -n 19 k6 run --quiet --no-color --summary-export "$dir/k6-resumen.json" "$script" >"$dir/k6-salida.txt" 2>&1 &
  pid=$!
  vigilar "$pid" "$dir" &
  local vig=$!
  wait "$pid"
  rc=$?
  wait "$vig"
  return "$rc"
}

registro_iniciar() { # csv
  tests/record-timeline.sh "$1" "$PROM" &
  PID_REGISTRO=$!
}
registro_parar() { [ -n "$PID_REGISTRO" ] && kill "$PID_REGISTRO" 2>/dev/null && wait "$PID_REGISTRO" 2>/dev/null; PID_REGISTRO=""; }

# Reinicios por OOM (o cualquiera) de Core y Documentos, para el resumen.
reinicios() {
  "${K[@]}" get pods -l 'app.kubernetes.io/name in (core,documentos)' -o json | jq -c '[.items[]
    | {pod: .metadata.name, reinicios: ([.status.containerStatuses[]?.restartCount] | add // 0),
       ultimo: ([.status.containerStatuses[]?.lastState.terminated.reason // empty] | first // null)}]'
}

# Espera a que Core vuelva a su mínimo (2 deseadas y 2 listas) y los demás estén listos.
esperar_reposo() { # segundos máximos
  local fin=$((SECONDS + $1))
  while [ "$SECONDS" -lt "$fin" ]; do
    read -r d l < <("${K[@]}" get deploy core -o json | jq -r '"\(.spec.replicas) \(.status.readyReplicas // 0)"')
    if [ "$d" = 2 ] && [ "$l" = 2 ] && "${K[@]}" rollout status deploy/documentos --timeout=5s >/dev/null 2>&1 &&
      "${K[@]}" rollout status deploy/web --timeout=5s >/dev/null 2>&1; then
      return 0
    fi
    sleep 10
  done
  return 1
}
