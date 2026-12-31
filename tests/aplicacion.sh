#!/usr/bin/env bash
# Comprueba la aplicación ya levantada (scripts/local-up.sh): pods, migraciones, rutas del
# ingress, inicio de sesión y métricas. No cambia nada; se puede repetir.
#   PUERTO=18080 tests/aplicacion.sh   si el clúster se creó con otro puerto
#   BACKEND_DIR=ruta                   el backend desplegado, si no es apps/backend
set -uo pipefail
export PATH="$HOME/.local/bin:$PATH" KUBECONFIG="$HOME/.kube/config"
cd "$(dirname "$0")/.." || exit 1
K=(kubectl --context k3d-propuestas -n propuestas)
APP="http://propuestas.localhost:${PUERTO:-8090}"
UID_ESPERADO=1000730000
MIGRACIONES="$(find "${BACKEND_DIR:-apps/backend}/core/src/main/resources/db/migration" -name 'V*.sql' | wc -l)"
FALLOS=0

ok() { # descripción, obtenido, esperado
  if [ "$2" = "$3" ]; then echo "OK    $1"; else echo "FALLA $1: esperado «$3», obtenido «$2»"; FALLOS=$((FALLOS + 1)); fi
}
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

echo "== Pods [$SECONDS s]"
# El HPA puede estar añadiendo o quitando réplicas de Core (p. ej., tras la carga del e2e): se espera a
# que cada Deployment esté estable en vez de leer la preparación en un instante.
for d in core documentos web; do
  "${K[@]}" rollout status deploy "$d" --timeout=180s >/dev/null 2>&1
done
pods_vivos() { # pods de larga vida que no se están borrando
  "${K[@]}" get pods -l '!prueba,!job-name' -o json | jq '[.items[] | select(.metadata.deletionTimestamp == null)]'
}
listos() { # selector -> pods listos en este momento (nombre IP), sin los que se están borrando
  "${K[@]}" get pods -l "$1" -o json | jq -r '.items[] | select(.metadata.deletionTimestamp == null)
    | select(any(.status.conditions[]?; .type == "Ready" and .status == "True")) | "\(.metadata.name) \(.status.podIP)"'
}
for _ in $(seq 90); do
  [ "$(pods_vivos | jq '[.[] | select(any(.status.conditions[]?; .type == "Ready" and .status == "True") | not)] | length')" = 0 ] && break
  sleep 2
done
for d in "core 2" "documentos 1" "web 1"; do
  read -r n r <<<"$d"
  read -r listas deseadas < <("${K[@]}" get deploy "$n" -o json | jq -r '"\(.status.readyReplicas // 0) \(.spec.replicas)"')
  # Core lo escala el HPA: al menos su mínimo (2), y todas las deseadas listas.
  ok "$n con $r réplica(s) lista(s) como mínimo" "$([ "$listas" -ge "$r" ] && [ "$listas" -eq "$deseadas" ] && echo sí || echo "$listas de $deseadas")" sí
done
# Hora de arranque del kubelet de cada nodo ({nodo: epoch}). Un reinicio que solo explica el
# arranque del nodo (p. ej., la laptop se apagó) no es un fallo de la aplicación: tests/lib/reinicios.jq.
arranques_nodos() {
  for n in $(kubectl --context k3d-propuestas get nodes -o jsonpath='{.items[*].metadata.name}'); do
    s="$(kubectl --context k3d-propuestas get --raw "/api/v1/nodes/$n/proxy/metrics" 2>/dev/null |
      awk '/^process_start_time_seconds / {printf "%d", $2}')"
    jq -n --arg n "$n" --arg s "$s" '{($n): (if $s == "" then null else ($s | tonumber) end)}'
  done | jq -s 'add // {}'
}
reinicios() { # pod sin_explicar explicados
  pods_vivos | jq -r --argjson arranques "$(arranques_nodos)" -f tests/lib/reinicios.jq
}
total_reinicios() { # pod total: para ver si alguno reinicia mientras corre la prueba
  pods_vivos | jq -r '.[] | "\(.metadata.name) \([.status.containerStatuses[]?, .status.initContainerStatuses[]? | .restartCount] | add // 0)"'
}
total_reinicios | sort >"$TMP/reinicios-inicio"
# Todos los pods de larga vida: listos, sin reinicios y con el usuario que fija el overlay.
while read -r pod listo; do
  ok "$pod listo" "$listo" True
  ok "$pod con UID $UID_ESPERADO" "$("${K[@]}" exec "$pod" -- id -u 2>/dev/null </dev/null)" "$UID_ESPERADO"
done < <(pods_vivos | jq -r '.[] | "\(.metadata.name) \(.status.conditions[]? | select(.type == "Ready").status)"')
while read -r pod sin_explicar explicados; do
  ok "$pod sin reinicios" "$sin_explicar" 0
  [ "$explicados" -gt 0 ] && echo "      $pod: $explicados reinicio(s) por el arranque del nodo; no cuentan"
done < <(reinicios)
# Todos los contenedores (también init y Jobs) sin privilegios: lo que exigirá OpenShift.
while read -r contenedor estado; do
  ok "$contenedor sin privilegios" "$estado" "noroot sin-escalada raíz-solo-lectura sin-capacidades sin-token"
done < <("${K[@]}" get pods -o json | jq -r '.items[] | .metadata.name as $p | .spec as $s |
  ($s.containers + ($s.initContainers // []))[] | .securityContext as $c |
  "\($p)/\(.name) \(if ($c.runAsNonRoot // $s.securityContext.runAsNonRoot) == true and ($c.privileged // false) == false then "noroot" else "ROOT" end) \(if $c.allowPrivilegeEscalation == false then "sin-escalada" else "ESCALADA" end) \(if $c.readOnlyRootFilesystem == true then "raíz-solo-lectura" else "RAÍZ-ESCRIBIBLE" end) \(if ($c.capabilities.drop // []) == ["ALL"] and ($c.capabilities.add // []) == [] then "sin-capacidades" else "CAPACIDADES" end) \(if $s.automountServiceAccountToken == false and ($s.hostNetwork // false) == false then "sin-token" else "TOKEN-O-RED-DEL-NODO" end)"')
# En la laptop, hasta 4 réplicas (overlay local); la base conserva 2–6.
ok "HPA de Core: 2 a 4 por CPU" \
  "$("${K[@]}" get hpa core -o jsonpath='{.spec.minReplicas}-{.spec.maxReplicas} {.spec.metrics[0].resource.name}')" "2-4 cpu"
for _ in $(seq 30); do
  cpu="$("${K[@]}" get hpa core -o jsonpath='{.status.currentMetrics[0].resource.current.averageUtilization}')"
  [ -n "$cpu" ] && break
  sleep 2
done
ok "HPA de Core lee la CPU" "$([ -n "$cpu" ] && echo sí)" sí
ok "PDB de Core" "$("${K[@]}" get pdb core -o jsonpath='{.spec.minAvailable}')" 1

echo "== Migraciones con dos réplicas [$SECONDS s]"
sql() { "${K[@]}" exec postgres-0 -- psql -U propuestas -d propuestas -Atqc "$1" 2>/dev/null; }
ok "historial de Flyway: $MIGRACIONES filas, sin repetir, todas correctas" \
  "$(sql "SELECT count(*), count(DISTINCT version), count(DISTINCT installed_rank), bool_and(success) FROM flyway_schema_history")" \
  "$MIGRACIONES|$MIGRACIONES|$MIGRACIONES|t"
ok "versiones 001 a $(printf %03d "$MIGRACIONES") en orden" \
  "$(sql "SELECT string_agg(version, ' ' ORDER BY installed_rank) FROM flyway_schema_history")" \
  "$(seq -f %03g -s ' ' 1 "$MIGRACIONES")"
# Una réplica aplica y la otra encuentra el esquema al día. Si los pods se recrearon, ninguna aplica.
# Solo cuentan los pods listos ahora: los que el HPA está creando aún no han pasado por Flyway.
aplicaron=0
mapfile -t CORE_LISTOS < <(listos app.kubernetes.io/name=core | cut -d' ' -f1)
ok "al menos 2 réplicas de Core listas para revisar Flyway" "$([ "${#CORE_LISTOS[@]}" -ge 2 ] && echo sí || echo "${#CORE_LISTOS[@]}")" sí
for pod in "${CORE_LISTOS[@]}"; do
  linea="$("${K[@]}" logs "$pod" -c core | grep '^{' | jq -r 'select(.loggerName | startswith("org.flywaydb.core.internal.command.DbMigrate")) | .message' |
    grep -E 'Successfully applied|up to date')"
  echo "      $pod: $linea"
  grep -qE 'Successfully applied [1-9]' <<<"$linea" && aplicaron=$((aplicaron + 1))
  ok "$pod terminó Flyway" "$([ -n "$linea" ] && echo sí)" sí
done
ok "como mucho una réplica aplicó migraciones" "$([ "$aplicaron" -le 1 ] && echo sí)" sí

echo "== Ingress: lo publicado [$SECONDS s]"
codigo() { curl -s -o "$TMP/cuerpo" -w '%{http_code}' "$@"; }
ok "web responde en /" "$(codigo "$APP/")" 200
cp "$TMP/cuerpo" "$TMP/web"
ok "web entrega la aplicación" "$(grep -c '<div id="root">' "$TMP/web")" 1
ok "API responde en /api" "$(codigo "$APP/api/v1/config/display")" 200
# La clave sale del Secret y llega a curl por la entrada estándar, nunca como argumento.
login() { # correo, clave
  CLAVE="$2" jq -n --arg e "$1" '{email: $e, password: env.CLAVE}' |
    curl -s -o "$TMP/login" -w '%{http_code}' -H 'Content-Type: application/json' --data @- "$APP/api/v1/auth/login"
}
CLAVE_ADMIN="$("${K[@]}" get secret core -o jsonpath='{.data.SEED_ADMIN_PASSWORD}' | base64 -d)"
ok "inicio de sesión de admin con la clave del Secret" "$(login admin@uce.edu.ec "$CLAVE_ADMIN")" 200
TOKEN="$(jq -r '.accessToken // empty' "$TMP/login")"
ok "el inicio de sesión entrega un token" "$([ -n "$TOKEN" ] && echo sí)" sí
ok "la clave pública de ejemplo ya no entra" "$(login admin@uce.edu.ec admin)" 401
ok "la API acepta el token" "$(curl -s -o /dev/null -w '%{http_code}' -K <(printf 'header = "Authorization: Bearer %s"\n' "$TOKEN") "$APP/api/v1/proyectos")" 200

echo "== Ingress: lo que no se publica [$SECONDS s]"
for r in /q/health /q/health/live /q/health/ready /q/metrics /q/openapi /q/swagger-ui /api/q/metrics; do
  ok "$r no responde" "$(codigo "$APP$r")" 404
done
# Lo que no es /api ni /q cae en la web, que devuelve la propia aplicación.
for r in /internal/v1/export /propuestas-documentos/exports/ /metrics; do
  codigo "$APP$r" >/dev/null
  ok "$r entrega la web, no el servicio" "$(cmp -s "$TMP/cuerpo" "$TMP/web" && echo web)" web
done
ok "POST a Documentos no llega" "$(codigo -X POST -H 'Content-Type: application/json' -d '{}' "$APP/internal/v1/export")" 405
for h in documentos rustfs prometheus mailpit core; do
  ok "host $h sin ruta" "$(codigo -H "Host: $h" "$APP/")" 404
done

echo "== Red entre los pods reales [$SECONDS s]"
conecta() { # deployment, destino, puerto, esperado (desde un pod listo, no uno que el HPA está creando)
  local r pod
  pod="$(listos "app.kubernetes.io/name=$1" | head -1 | cut -d' ' -f1)"
  for _ in 1 2 3; do
    # shellcheck disable=SC2016 # se expande dentro del pod
    r="$("${K[@]}" exec "${pod:-deploy/$1}" -- bash -c 'timeout 3 bash -c "exec 3<>/dev/tcp/$1/$2" 2>/dev/null && echo pasa || echo bloqueado' sh "$2" "$3" 2>/dev/null </dev/null)"
    [ "$r" = "$4" ] && break
  done
  ok "$1 -> $2:$3 $4" "$r" "$4"
}
conecta core documentos 8081 pasa
conecta core postgres 5432 pasa
conecta core rustfs 9000 pasa
conecta core mailpit 1025 pasa
conecta documentos rustfs 9000 pasa
conecta documentos postgres 5432 bloqueado
conecta documentos core 8080 bloqueado
conecta core documentos 9000 bloqueado

echo "== Prometheus [$SECONDS s]"
# Cada réplica lista de Core y Documentos debe estar UP; las que el HPA está creando aún pueden no
# aparecer o estar DOWN. El conjunto de listas se recalcula en cada intento.
for _ in $(seq 20); do
  esperados="$( { listos app.kubernetes.io/name=core | sed 's/^/core /'; listos app.kubernetes.io/name=documentos | sed 's/^/documentos /'; } |
    awk '{print $1, $3 ":9000 up"}' | sort | paste -sd,)"
  vistos="$("${K[@]}" exec deploy/prometheus -- wget -qO- http://localhost:9090/api/v1/targets 2>/dev/null |
    jq -r '[.data.activeTargets[] | "\(.labels.job) \(.labels.instance) \(.health)"] | .[]' | sort |
    grep -Fxf <(tr , '\n' <<<"$esperados") | paste -sd,)"
  [ "$vistos" = "$esperados" ] && break
  sleep 3
done
ok "al menos 2 réplicas de Core y 1 de Documentos listas" \
  "$([ "$(grep -o 'core ' <<<"$esperados" | wc -l)" -ge 2 ] && [ "$(grep -o 'documentos ' <<<"$esperados" | wc -l)" -ge 1 ] && echo sí)" sí
ok "cada réplica lista de Core y Documentos en UP" "$vistos" "$esperados"

# Cualquier reinicio durante la prueba es un fallo, sea cual sea su causa.
ok "ningún pod reinició durante la prueba" \
  "$(join "$TMP/reinicios-inicio" <(total_reinicios | sort) 2>/dev/null | awk '$3 > $2 {print $1}' | paste -sd,)" ""

echo
echo "Fallos: $FALLOS ($SECONDS s)"
[ "$FALLOS" -eq 0 ]
