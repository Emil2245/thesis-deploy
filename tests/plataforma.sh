#!/usr/bin/env bash
# Comprueba la plataforma ya levantada (scripts/plataforma-up.sh). Se puede repetir: crea pods
# y datos temporales y los borra al terminar. Reinicia PostgreSQL y RustFS.
set -uo pipefail
export PATH="$HOME/.local/bin:$PATH" KUBECONFIG="$HOME/.kube/config"
cd "$(dirname "$0")/.." || exit 1
K=(kubectl --context k3d-propuestas -n propuestas)
UID_ESPERADO=1000730000
BUCKET=propuestas-documentos
MARCA="prueba-$(date +%s)"
FALLOS=0

ok() { # descripción, obtenido, esperado
  if [ "$2" = "$3" ]; then echo "OK    $1"; else echo "FALLA $1: esperado «$3», obtenido «$2»"; FALLOS=$((FALLOS + 1)); fi
}

PF=""
limpiar() {
  [ -n "$PF" ] && kill "$PF" 2>/dev/null
  "${K[@]}" delete pod -l prueba=plataforma --ignore-not-found --grace-period=0 --force >/dev/null 2>&1
  "${K[@]}" exec postgres-0 -- psql -d propuestas -qc 'DROP TABLE IF EXISTS prueba_plataforma' >/dev/null 2>&1
}
trap limpiar EXIT

echo "== Pods sanos y con usuario arbitrario [$SECONDS s]"
# El HPA puede estar creando o quitando réplicas de Core: se espera, con plazo, a que todo Deployment
# esté estable y cada pod que no se está borrando esté listo, en vez de leerlo en un instante.
for d in $("${K[@]}" get deploy -o name); do "${K[@]}" rollout status "$d" --timeout=180s >/dev/null 2>&1; done
pods_vivos() { "${K[@]}" get pods -l '!prueba,!job-name' -o json | jq '[.items[] | select(.metadata.deletionTimestamp == null)]'; }
for _ in $(seq 90); do
  [ "$(pods_vivos | jq '[.[] | select(any(.status.conditions[]?; .type == "Ready" and .status == "True") | not)] | length')" = 0 ] && break
  sleep 2
done
while read -r pod listo; do
  ok "$pod listo" "$listo" True
  ok "$pod con UID $UID_ESPERADO" "$("${K[@]}" exec "$pod" -- id -u 2>/dev/null </dev/null)" "$UID_ESPERADO"
done < <(pods_vivos | jq -r '.[] | "\(.metadata.name) \(.status.conditions[]? | select(.type == "Ready").status)"')
ok "Job rustfs-init completo" "$("${K[@]}" get job rustfs-init -o jsonpath='{.status.succeeded}')" 1

# Pods con las etiquetas de los servicios. Responden HTTP en sus puertos y nunca están listos,
# para no recibir tráfico de los Services reales.
pod() { # nombre, etiqueta, puertos, Secret con las cuentas de RustFS (opcional)
  jq -n --arg n "$1" --arg e "$2" --arg p "$3" --arg s "${4:-}" --argjson u "$UID_ESPERADO" \
    --arg i "$("${K[@]}" get job rustfs-init -o jsonpath='{.spec.template.spec.containers[0].image}')" '{
    apiVersion: "v1", kind: "Pod",
    metadata: {name: $n, labels: {prueba: "plataforma", "app.kubernetes.io/name": $e}},
    spec: {
      automountServiceAccountToken: false, enableServiceLinks: false, terminationGracePeriodSeconds: 0,
      securityContext: {runAsNonRoot: true, runAsUser: $u, runAsGroup: 0, fsGroup: $u, seccompProfile: {type: "RuntimeDefault"}},
      containers: [{
        name: "prueba", image: $i,
        command: ["sh", "-c", "cat > /tmp/r <<X\n#!/bin/sh\nwhile read -r l && [ \\${#l} -gt 1 ]; do :; done\nprintf \"HTTP/1.0 200 OK\\r\\nContent-Type: text/plain; version=0.0.4\\r\\n\\r\\nprueba_plataforma 1\\n\"\nX\nchmod +x /tmp/r; for p in \($p); do nc -lk -p $p -e /tmp/r & done; sleep 600"],
        envFrom: (if $s == "" then [] else [{secretRef: {name: $s}}] end),
        env: [{name: "HOME", value: "/tmp"}],
        readinessProbe: {exec: {command: ["false"]}},
        resources: {requests: {cpu: "10m", memory: "16Mi"}, limits: {memory: "64Mi"}},
        securityContext: {allowPrivilegeEscalation: false, readOnlyRootFilesystem: true, capabilities: {drop: ["ALL"]}},
        volumeMounts: [{name: "tmp", mountPath: "/tmp"}]
      }],
      volumes: [{name: "tmp", emptyDir: {}}]
    }}' | "${K[@]}" apply -f - >/dev/null
}
pod prueba-core core "8080 9000"
pod prueba-documentos documentos "8081 9000"
pod prueba-web web 8080
pod prueba-ajena ajena 8080
pod prueba-admin rustfs-init "" rustfs-init
"${K[@]}" wait --for=jsonpath='{.status.phase}'=Running pod -l prueba=plataforma --timeout=90s >/dev/null ||
  { echo "FALLA los pods temporales no arrancan"; exit 1; }
ip() { "${K[@]}" get pod "$1" -o jsonpath='{.status.podIP}'; }
CORE="$(ip prueba-core)" DOCUMENTOS="$(ip prueba-documentos)" WEB="$(ip prueba-web)"

en() { # origen, orden...
  local o="$1"; shift
  case "$o" in
    prometheus) "${K[@]}" exec deploy/prometheus -- "$@" ;;
    traefik) kubectl --context k3d-propuestas -n kube-system exec deploy/traefik -- "$@" ;;
    *) "${K[@]}" exec "prueba-$o" -- "$@" ;;
  esac
}
conecta() { # origen, destino, puerto, esperado; si falla el propio exec no devuelve nada
  local r=""
  for _ in 1 2 3 4 5 6; do
    # shellcheck disable=SC2016 # se expande dentro del pod
    r="$(en "$1" sh -c 'nc -z -w 2 "$1" "$2" 2>/dev/null && echo pasa || echo bloqueado' sh "$2" "$3" 2>/dev/null </dev/null)"
    # Las reglas tardan un momento en incluir a un pod nuevo.
    [ "$r" = "$4" ] && break
    sleep 1
  done
  echo "$r"
}
caminos() { # esperado; lee «origen destino puerto [nombre]» y los prueba a la vez
  local de a puerto nombre r
  while IFS='|' read -r nombre r; do
    ok "$nombre" "$r" "$1"
  done < <(
    while read -r de a puerto nombre; do
      echo "$de -> ${nombre:-$a}:$puerto $1|$(conecta "$de" "$a" "$puerto" "$1")" &
    done
    wait
  )
}

echo "== NetworkPolicy: lo permitido [$SECONDS s]"
caminos pasa <<FIN
core postgres 5432
core rustfs 9000
core mailpit 1025
core $DOCUMENTOS 8081 documentos
documentos rustfs 9000
admin rustfs 9000
prometheus $CORE 9000 core
prometheus $DOCUMENTOS 9000 documentos
traefik $CORE 8080 core
traefik $WEB 8080 web
traefik 10.43.0.1 443 API-de-Kubernetes
FIN
ok "ajena resuelve DNS" "$(en ajena nslookup postgres.propuestas.svc.cluster.local >/dev/null 2>&1 && echo sí)" sí

echo "== NetworkPolicy: lo bloqueado [$SECONDS s]"
IP_POSTGRES="$(ip postgres-0)"
caminos bloqueado <<FIN
ajena postgres 5432
ajena $IP_POSTGRES 5432 pod-de-postgres
ajena rustfs 9000
ajena prometheus 9090
ajena mailpit 1025
ajena $CORE 8080 core
ajena 10.43.0.1 443 API-de-Kubernetes
web postgres 5432
web rustfs 9000
web $CORE 8080 core
documentos postgres 5432
documentos $CORE 8080 core
core prometheus 9090
core $WEB 8080 web
core mailpit 8025
core 10.43.0.1 443 API-de-Kubernetes
admin postgres 5432
prometheus postgres 5432
prometheus $CORE 8080 core
traefik $DOCUMENTOS 8081 documentos
traefik $CORE 9000 core
traefik postgres.propuestas 5432
traefik rustfs.propuestas 9000
traefik prometheus.propuestas 9090
FIN

echo "== Prometheus [$SECONDS s]"
prom() { en prometheus wget -qO- "http://localhost:9090/api/v1/$1" 2>/dev/null; }
ok "configuración con los dos destinos" \
  "$(prom status/config | jq -r '.data.yaml' | grep -cE 'job_name: (core|documentos)$')" 2
ok "reglas cargadas y sin errores" \
  "$(prom rules | jq -r '[.data.groups[].rules[] | select(.health != "err").name] | sort | join(" ")')" \
  "DestinoCaido Errores5xx LatenciaP95Alta SinDestinos"
for s in "core $CORE" "documentos $DOCUMENTOS"; do
  read -r job destino <<<"$s"
  for _ in $(seq 20); do
    v="$(prom "query?query=up%7Binstance%3D%22$destino:9000%22%7D" | jq -r '.data.result[0] | "\(.metric.job) \(.value[1])"')"
    [ "$v" = "$job 1" ] && break
    sleep 2
  done
  ok "descubre por DNS el pod de $job" "$v" "$job 1"
done

echo "== PostgreSQL [$SECONDS s]"
sql() { "${K[@]}" exec postgres-0 -- psql -U propuestas -d propuestas -Atqc "$1" 2>/dev/null; }
ok "versión 18, UTF-8 y uuidv7()" \
  "$(sql "SELECT current_setting('server_version_num')::int / 10000, current_setting('server_encoding'), uuid_extract_version(uuidv7())")" "18|UTF8|7"
ok "propuestas puede crear la extensión unaccent" \
  "$(sql "BEGIN; CREATE EXTENSION IF NOT EXISTS unaccent; SELECT unaccent('ñandú'); ROLLBACK")" "nandu"
por_red() { # clave
  # shellcheck disable=SC2016 # se expande dentro del pod
  "${K[@]}" exec postgres-0 -- env "PGHOST=$IP_POSTGRES" sh -c \
    'PGPASSWORD=${1:-$POSTGRESQL_PASSWORD} psql -U propuestas -d propuestas -Atqc "SELECT 1"' sh "$1" 2>/dev/null || echo rechazada
}
ok "por red entra con su clave" "$(por_red "")" 1
ok "por red no entra con otra clave" "$(por_red mala)" rechazada

echo "== RustFS: permisos de cada cuenta [$SECONDS s]"
PUERTO_S3="$(shuf -i 20000-40000 -n 1)"
abrir_s3() {
  [ -n "$PF" ] && kill "$PF" 2>/dev/null
  "${K[@]}" port-forward svc/rustfs "$PUERTO_S3:9000" >/dev/null 2>&1 &
  PF=$!
  curl -s -o /dev/null --retry 20 --retry-delay 1 --retry-all-errors "http://127.0.0.1:$PUERTO_S3/health"
}
dato() { "${K[@]}" get secret rustfs-init -o "jsonpath={.data.$1}" | base64 -d; }
declare -A CUENTA
for c in ADMIN CORE DOCUMENTOS; do CUENTA[$c]="$(dato "${c}_ACCESS_KEY"):$(dato "${c}_SECRET_KEY")"; done
s3() { # cuenta o ANONIMO, ruta, opciones de curl; la clave no va en los argumentos
  local c="$1" ruta="$2"; shift 2
  if [ "$c" = ANONIMO ]; then
    curl -s "$@" "http://127.0.0.1:$PUERTO_S3/$ruta"
  else
    curl -s -K <(printf 'user = "%s"\n' "${CUENTA[$c]}") --aws-sigv4 aws:amz:us-east-1:s3 "$@" "http://127.0.0.1:$PUERTO_S3/$ruta"
  fi
}
codigo() { s3 "$@" -o /dev/null -w '%{http_code}'; }
abrir_s3
OBJ="$BUCKET/exports/$MARCA"
ok "documentos escribe en exports/" "$(codigo DOCUMENTOS "$OBJ" -X PUT --data-binary "$MARCA")" 200
ok "documentos no sobrescribe si lo pide así" "$(codigo DOCUMENTOS "$OBJ" -X PUT --data-binary otro -H 'If-None-Match: *')" 412
ok "documentos lee" "$(s3 DOCUMENTOS "$OBJ")" "$MARCA"
ok "core lee" "$(s3 CORE "$OBJ")" "$MARCA"
ok "core recibe 404 si el objeto no existe" "$(codigo CORE "$OBJ-no")" 404
ok "admin escribe fuera de exports/" "$(codigo ADMIN "$BUCKET/$MARCA" -X PUT --data-binary x)" 200
ok "core no escribe" "$(codigo CORE "$OBJ-core" -X PUT --data-binary x)" 403
ok "documentos no escribe fuera de exports/" "$(codigo DOCUMENTOS "$BUCKET/$MARCA-2" -X PUT --data-binary x)" 403
for c in CORE DOCUMENTOS ANONIMO; do
  ok "$c no borra" "$(codigo "$c" "$OBJ" -X DELETE)" 403
  ok "$c no lista" "$(codigo "$c" "$BUCKET?list-type=2&prefix=exports%2F")" 403
  ok "$c no lee fuera de exports/" "$(codigo "$c" "$BUCKET/$MARCA")" 403
done
ok "anónimo no lee" "$(codigo ANONIMO "$OBJ")" 403
ok "anónimo no escribe" "$(codigo ANONIMO "$OBJ-anonimo" -X PUT --data-binary x)" 403

echo "== Datos tras borrar los pods [$SECONDS s]"
sql "CREATE TABLE IF NOT EXISTS prueba_plataforma (v text); INSERT INTO prueba_plataforma VALUES ('$MARCA')"
"${K[@]}" delete pod postgres-0 --wait >/dev/null
"${K[@]}" delete pod -l app.kubernetes.io/name=rustfs --wait >/dev/null
"${K[@]}" rollout status statefulset/postgres --timeout=120s >/dev/null
"${K[@]}" rollout status deployment/rustfs --timeout=120s >/dev/null
ok "PostgreSQL conserva los datos" "$(sql "SELECT v FROM prueba_plataforma WHERE v = '$MARCA'")" "$MARCA"
ok "PostgreSQL cerró limpio" \
  "$("${K[@]}" logs postgres-0 | grep -c 'was not properly shut down')" 0
abrir_s3
ok "RustFS conserva el archivo y la cuenta de core" "$(s3 CORE "$OBJ")" "$MARCA"

echo "== Repetir no cambia nada [$SECONDS s]"
estado() { # cuentas, políticas y reglas de RustFS, sin fechas
  # shellcheck disable=SC2016 # se expande dentro del pod
  en admin sh -c 'export RC_HOST_r="http://$ADMIN_ACCESS_KEY:$ADMIN_SECRET_KEY@rustfs:9000"
    rc --json bucket list r/
    rc --json admin user list r
    for u in core documentos; do rc --json admin user info r $u; rc --json admin policy info r $u; done
    rc bucket lifecycle rule export r/propuestas-documentos' |
    jq -S 'del(.. | .create_date?, .update_date?, .last_modified?) | (.users? // empty) |= sort_by(.accessKey)'
}
versiones() { "${K[@]}" get secret -o json | jq -r '.items[].metadata | "\(.name) \(.uid) \(.resourceVersion)"' | sort; }
antes="$(estado)"
ok "una sola regla: exports/, 1 día" \
  "$(jq -c 'select(.rules).rules[] | [.prefix, .status, .expiration.days]' <<<"$antes")" '["exports/","Enabled",1]'
"${K[@]}" delete job rustfs-init --wait >/dev/null
"${K[@]}" apply -k k8s/overlays/local >/dev/null
"${K[@]}" wait --for=condition=Complete job/rustfs-init --timeout=120s >/dev/null
ok "Job repetido sin error" "$("${K[@]}" get job rustfs-init -o jsonpath='{.status.succeeded}/{.status.failed}')" "1/"
despues="$(estado)"
ok "Job repetido sin cambios en RustFS" "$(diff <(echo "$antes") <(echo "$despues") && echo igual)" igual
antes="$(versiones)"
scripts/secretos.sh >/dev/null
ok "secretos.sh repetido" "$?" 0
ok "Secrets sin cambios" "$(diff <(echo "$antes") <(versiones) && echo igual)" igual

for o in "$OBJ" "$BUCKET/$MARCA"; do ok "limpieza de $o" "$(codigo ADMIN "$o" -X DELETE)" 204; done

echo
echo "Fallos: $FALLOS ($SECONDS s)"
[ "$FALLOS" -eq 0 ]
