#!/usr/bin/env bash
# Ejecuta la colección Bruno del backend en k3d sobre una base desechable, como pide la colección (no es
# idempotente). Crea una base nueva en el PostgreSQL del clúster y un pod temporal de Core con la misma
# imagen y configuración que el Deployment, pero apuntando a esa base y sin estar nunca listo (no recibe
# tráfico del Service ni lo ve Prometheus). Bruno le llega por port-forward. Al terminar borra el pod y
# la base. Documentos, RustFS y Mailpit son los del clúster.
#   - Carpetas 01 a 04 (heredadas): con dos cuentas nuevas; los enlaces de verificación y de
#     restablecimiento se leen en Mailpit.
#   - Carpetas 05 a 12: con John, Ana, admin y el catálogo, que carga scripts/datos.sh en la base nueva.
# Entorno: api/bruno/environments/k3d.bru. La clave de admin sale del Secret `core`; todas llegan a Bruno por
# variables de entorno (BRU_*), nunca por argumentos ni archivos versionados.
# Crea un pod: correrlo con el candado exclusivo si hay otras pruebas sobre el clúster.
#   BRUNO_DIR=... tests/bruno.sh [carpeta...]     por defecto, todas
#   INFORMES=/ruta tests/bruno.sh    guarda los informes JSON de Bruno (llevan tokens de la base desechable)
set -uo pipefail
export PATH="$HOME/.local/bin:$PATH"
cd "$(dirname "$0")/.." || exit 1
RAIZ="$(cd .. && cd .. && pwd)"
BRUNO_DIR="${BRUNO_DIR:-$RAIZ/thesis-back-quarkus-worktrees/k3d/api/bruno}"
# shellcheck source=tests/lib/cuentas.sh
source tests/lib/cuentas.sh
K=(kubectl --context "${CONTEXTO:-k3d-propuestas}" -n "${NAMESPACE:-propuestas}")
command -v bru >/dev/null || { echo "Falta bru." >&2; exit 1; }
TMP="$(mktemp -d)"
chmod 700 "$TMP"
M="$(date +%s)"
BASE="bruno_$M"
POD="core-bruno-$M"
PF_CORE=""
PF_MAILPIT=""
limpiar() {
  kill $PF_CORE $PF_MAILPIT 2>/dev/null
  "${K[@]}" delete pod "$POD" --ignore-not-found --wait=false >/dev/null 2>&1
  for _ in $(seq 30); do
    "${K[@]}" get pod "$POD" >/dev/null 2>&1 || break
    sleep 2
  done
  "${K[@]}" exec postgres-0 -- psql -U postgres -qc "DROP DATABASE IF EXISTS $BASE WITH (FORCE)" >/dev/null 2>&1 </dev/null
  [ -n "${INFORMES:-}" ] && mkdir -p "$INFORMES" && cp "$TMP"/*.json "$INFORMES"/ 2>/dev/null
  rm -rf "$TMP"
}
trap limpiar EXIT
secreto() { "${K[@]}" get secret core -o jsonpath="{.data.$1}" | base64 -d; }
libre() { echo $((20000 + RANDOM % 20000)); }

CARPETAS=("$@")
[ ${#CARPETAS[@]} -gt 0 ] || mapfile -t CARPETAS < <(cd "$BRUNO_DIR" && compgen -G '[0-9][0-9]-*' | sort)

echo "== Base $BASE y pod $POD [$SECONDS s]"
"${K[@]}" exec postgres-0 -- psql -U postgres -qc "CREATE DATABASE $BASE OWNER propuestas" </dev/null || exit 1
"${K[@]}" get deploy core -o json | jq --arg pod "$POD" --arg base "$BASE" '{
  apiVersion: "v1", kind: "Pod",
  metadata: {name: $pod, labels: {"app.kubernetes.io/name": "core", "app.kubernetes.io/part-of": "propuestas", prueba: "bruno"}},
  spec: (.spec.template.spec | del(.initContainers) | .restartPolicy = "Never" |
    .containers |= map(
      .env |= map(if .name == "DB_URL" then .value = "jdbc:postgresql://postgres:5432/\($base)" else . end) |
      del(.livenessProbe, .startupProbe) |
      .readinessProbe = {tcpSocket: {port: 1}, periodSeconds: 30}))
}' | "${K[@]}" apply -f - >/dev/null || exit 1
P_CORE="$(libre)"
# port-forward se cierra si una conexión falla: se abre solo cuando Core ya escucha.
for _ in $(seq 90); do
  grep -q '"message":"propuestas-api .* started in' < <("${K[@]}" logs "$POD" 2>/dev/null) && break
  sleep 2
done
"${K[@]}" port-forward "pod/$POD" "$P_CORE:8080" >/dev/null 2>&1 &
PF_CORE=$!
for _ in $(seq 10); do
  [ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$P_CORE/api/v1/config/display")" = 200 ] && break
  sleep 1
done
[ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$P_CORE/api/v1/config/display")" = 200 ] ||
  { echo "FALLA Core temporal no responde"; "${K[@]}" logs "$POD" --tail=20; exit 1; }
echo "      Core temporal listo en $SECONDS s"
# Los datos, con el backend de la colección (o el de BACKEND_DIR), que debe ser la versión desplegada.
BACKEND_DIR="${BACKEND_DIR:-$BRUNO_DIR/../..}" BASE="$BASE" EJEMPLOS=no scripts/datos.sh k3d || exit 1
P_MAILPIT="$(libre)"
"${K[@]}" port-forward svc/mailpit "$P_MAILPIT:8025" >/dev/null 2>&1 &
PF_MAILPIT=$!

correr() { # nombre del informe, argumentos de bru (rutas y opciones)
  local n="$1"
  shift
  (cd "$BRUNO_DIR" && bru run "$@" --env k3d --env-var "baseUrl=http://127.0.0.1:$P_CORE/api/v1" \
    --reporter-json "$TMP/$n.json" --reporter-skip-all-headers >"$TMP/$n.log" 2>&1)
  jq -r '.[0].results[] | [.test.filename, (.response.status // "sin respuesta" | tostring),
     ([.testResults[]?, .assertionResults[]? | select(.status != "pass") | .description] | join("; ")),
     (.error // "" | tostring),
     (.response.data | if type == "object" then del(.accessToken, .refreshToken) else . end | tostring | .[0:200])
    ] | join("\u001f")' "$TMP/$n.json" |
    while IFS=$'\x1f' read -r archivo estado malos error cuerpo; do
      if [ -z "$malos" ] && [ -z "$error" ]; then
        echo "PASA  $archivo ($estado)"
      else
        echo "FALLA $archivo ($estado): ${malos}${error:+ error: $error}"
        echo "        respuesta: $cuerpo"
      fi
    done
}
archivos() { # carpeta, patrón de nombre -> rutas relativas a la colección, en orden
  (cd "$BRUNO_DIR" && compgen -G "$1/$2" | sort)
}
enlace() { # correo, asunto, texto previo al token -> token del último correo con ese asunto
  local id
  for _ in $(seq 15); do
    id="$(curl -s "http://127.0.0.1:$P_MAILPIT/api/v1/search?query=to:$1" |
      jq -r --arg a "$2" '[.messages[]? | select(.Subject == $a)][0].ID // empty')"
    [ -n "$id" ] && break
    sleep 1
  done
  curl -s "http://127.0.0.1:$P_MAILPIT/api/v1/message/$id" | jq -r '.Text // ""' | grep -o "$3[A-Za-z0-9_%-]*" | head -1 | sed "s#^$3##"
}

# Las heredadas usan dos cuentas nuevas, las mismas en las cuatro carpetas.
BRU_U1_PASSWORD="Bru$(openssl rand -hex 8)1"
BRU_U2_PASSWORD="Bru$(openssl rand -hex 8)2"
BRU_ADMIN_PASSWORD=""
export BRU_U1_PASSWORD BRU_U2_PASSWORD BRU_ADMIN_PASSWORD
U1="bru-u1-$M@example.test"
U2="bru-u2-$M@example.test"
CUENTAS=(--env-var "u1Email=$U1" --env-var "u2Email=$U2")

for c in "${CARPETAS[@]}"; do
  echo "== $c"
  case "$c" in
    01-*)
      mapfile -t antes < <(archivos "$c" 'TC-P01-0*')
      mapfile -t despues < <(archivos "$c" 'TC-P01-1*')
      correr "$c-a" "${antes[@]}" "${CUENTAS[@]}"
      BRU_U1_TOKEN_VERIFICACION="$(enlace "$U1" 'Verifica tu correo' 'verificar-email?token=')" \
        BRU_U2_TOKEN_VERIFICACION="$(enlace "$U2" 'Verifica tu correo' 'verificar-email?token=')" \
        correr "$c-b" "${despues[@]}" "${CUENTAS[@]}"
      ;;
    03-*)
      mapfile -t antes < <(archivos "$c" 'TC-P03-0[12]*')
      mapfile -t despues < <(archivos "$c" 'TC-P03-0[3-9]*')
      correr "$c-a" "${antes[@]}" "${CUENTAS[@]}"
      BRU_U1_TOKEN_RESET="$(enlace "$U1" 'Restablece tu contraseña' 'restablecer/')" \
        correr "$c-b" "${despues[@]}" "${CUENTAS[@]}"
      ;;
    0[24]-*)
      correr "$c" "$c" "${CUENTAS[@]}"
      ;;
    *)
      BRU_U1_PASSWORD="$CLAVE_PRUEBA" BRU_U2_PASSWORD="$CLAVE_PRUEBA" \
        BRU_ADMIN_PASSWORD="$(secreto SEED_ADMIN_PASSWORD)" correr "$c" "$c"
      ;;
  esac
done | tee "$TMP/resumen"

echo
echo "Peticiones: $(grep -c '^PASA' "$TMP/resumen") pasan, $(grep -c '^FALLA' "$TMP/resumen") fallan ($SECONDS s)"
grep -q '^PASA' "$TMP/resumen" && ! grep -q '^FALLA' "$TMP/resumen"
