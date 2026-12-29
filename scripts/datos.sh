#!/usr/bin/env bash
# Carga los datos con los que se trabaja: cuentas, catálogo y proyectos de ejemplo. Flyway solo crea el esquema.
# Usa los scripts del backend. Se puede repetir: no duplica ni pisa nada, y nunca borra.
#   scripts/datos.sh k3d|openshift|compose [paso]
# Pasos, en su orden; sin paso, los tres:
#   cuentas    administrador (con la clave generada en el despliegue), John y Ana
#   catalogo   bases centrales de insumos y plantillas de APU
#   ejemplos   proyectos de ejemplo, en la cuenta del administrador
#   revisar    aparte: solo dice si la base sirve para esta versión del backend; no carga nada
# Opciones, por variable:
#   CUENTAS_PRUEBA=no    crea solo al administrador, sin John ni Ana (su clave es pública)
#   EJEMPLOS=no          no carga los proyectos de ejemplo
#   CUENTA_ADMIN=correo  el administrador, si cambió de correo; debe existir ya
#   BACKEND_DIR=ruta     otra copia del backend (por defecto, apps/backend); debe ser la versión desplegada
#   ESPERA=segundos      cuánto esperar a que Core cree el esquema (por defecto, 180)
#   CONTEXTO, NAMESPACE, BASE    otro contexto o namespace de kubectl y otra base (los usa tests/bruno.sh)
# Sale con error si faltan las cuentas o el catálogo. Los ejemplos son opcionales: si fallan, solo avisa.
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"
cd "$(dirname "$0")/.."

uso() { sed -n '2,17p' "$0" >&2; exit 2; }
DESTINO="${1:-}" PASO="${2:-todo}"
BASE="${BASE:-propuestas}"
BACKEND="${BACKEND_DIR:-apps/backend}"
ADMIN=admin@uce.edu.ec
CUENTA="${CUENTA_ADMIN:-$ADMIN}"

# Sin otro contexto, el de k3d está siempre en este archivo.
[ "$DESTINO" != k3d ] || [ -n "${CONTEXTO:-}" ] || export KUBECONFIG="$HOME/.kube/config"
case "$DESTINO" in
  k3d) K=(kubectl --context "${CONTEXTO:-k3d-propuestas}" -n "${NAMESPACE:-propuestas}") LEVANTAR=scripts/local-up.sh ;;
  openshift) K=(oc) LEVANTAR=scripts/openshift-up.sh ;;
  compose) K=(docker compose) LEVANTAR="scripts/datos.sh compose" ;;
  *) uso ;;
esac
if [ "$DESTINO" = compose ]; then
  EXEC=("${K[@]}" exec -T postgres)
else
  EXEC=("${K[@]}" exec -i statefulset/postgres --)
fi
PSQL=("${EXEC[@]}" psql -U propuestas -d "$BASE")
case "$PASO" in todo | cuentas | catalogo | ejemplos | revisar) ;; *) uso ;; esac

# Las variables con que se llamó, para repetir una orden igual.
variables() {
  local v
  for v in BACKEND_DIR CONTEXTO NAMESPACE BASE CUENTAS_PRUEBA EJEMPLOS CUENTA_ADMIN; do
    [ -z "${ORIGINAL[$v]:-}" ] || printf '%s=%q ' "$v" "${ORIGINAL[$v]}"
  done
}
orden() { echo "$(variables)scripts/datos.sh $DESTINO${1:+ $1}"; } # paso (vacío: todo)
consulta() { "${PSQL[@]}" -qAtX -v ON_ERROR_STOP=1 -c "$1" </dev/null; }

# La misma suma que Flyway: CRC32 del archivo sin saltos de línea, con signo. gzip la deja al final.
suma() { tr -d '\r\n' <"$1" | gzip -c | tail -c 8 | od -An -td4 -N4 | tr -d ' '; }

# Compara el historial de Flyway con las migraciones del backend.
estado_base() { # -> sin-conexion, pendiente, distinta o al-dia
  local hay aplicadas esperadas f
  hay="$(consulta "SELECT to_regclass('flyway_schema_history') IS NOT NULL" 2>/dev/null)" || { echo sin-conexion; return; }
  [ "$hay" = t ] || { echo pendiente; return; }
  aplicadas="$(consulta "SELECT regexp_replace(script, '^.*/', '') || ' ' || coalesce(checksum, 0) FROM flyway_schema_history WHERE success" 2>/dev/null)" ||
    { echo sin-conexion; return; }
  esperadas="$(for f in "$BACKEND"/core/src/main/resources/db/migration/V*.sql; do echo "${f##*/} $(suma "$f")"; done)"
  if [ -n "$(LC_ALL=C comm -23 <(LC_ALL=C sort <<<"$aplicadas" | sed '/^$/d') <(LC_ALL=C sort <<<"$esperadas"))" ]; then
    echo distinta
  elif [ -n "$(LC_ALL=C comm -13 <(LC_ALL=C sort <<<"$aplicadas") <(LC_ALL=C sort <<<"$esperadas"))" ]; then
    echo pendiente
  else
    echo al-dia
  fi
}

explicar_base_distinta() {
  local parar="${K[*]} scale deployment/core --replicas=0" antes=""
  [ "$DESTINO" != compose ] || { parar="${K[*]} stop core" antes="${K[*]} up -d --wait && "; }
  cat >&2 <<FIN
La base «$BASE» se creó con otras migraciones que las de $BACKEND. Core no arranca con ella y no se carga nada.
No se ha borrado ningún dato.
  1. Compruebe que $BACKEND es la versión que despliega; si no lo es, indique la correcta con BACKEND_DIR.
  2. Si lo es, la base viene de una versión anterior y hay que crearla de nuevo. Si quiere una copia:
       ${EXEC[*]} pg_dump -U propuestas $BASE > copia.sql
  3. Estas órdenes BORRAN todos los datos de la base. Ejecútelas usted, en este orden:
       $parar
       ${EXEC[*]} psql -U postgres -c 'DROP DATABASE $BASE WITH (FORCE)' -c 'CREATE DATABASE $BASE OWNER propuestas'
       $antes$(variables)$LEVANTAR
FIN
}

esperar_esquema() {
  local fin=$((SECONDS + ${ESPERA:-180})) estado avisado=""
  while :; do
    estado="$(estado_base)"
    case "$estado" in
      al-dia) return 0 ;;
      distinta) explicar_base_distinta; return 1 ;;
    esac
    [ "$SECONDS" -lt "$fin" ] || break
    [ -n "$avisado" ] || echo "Esperando a que Core cree el esquema..."
    avisado=1
    sleep 3
  done
  if [ "$estado" = sin-conexion ]; then
    echo "No se pudo consultar la base «$BASE»:" >&2
    consulta "SELECT 1" >/dev/null || true
  else
    echo "Core no ha terminado de crear el esquema. Mire su registro: ${K[*]} logs $([ "$DESTINO" = compose ] || echo deployment/)core" >&2
  fi
  echo "No se cargó nada. Cuando esté resuelto: $(orden "${PASO#todo}")" >&2
  return 1
}

clave_admin() {
  if [ "$DESTINO" = compose ]; then
    # shellcheck disable=SC2016 # se expande dentro del contenedor
    "${K[@]}" exec -T core sh -c '. /etc/propuestas/claves/env; printf %s "$SEED_ADMIN_PASSWORD"' </dev/null
  else
    "${K[@]}" get secret core -o jsonpath='{.data.SEED_ADMIN_PASSWORD}' | base64 -d
  fi
}

# El script del backend crea siempre las tres cuentas. Aquí John y Ana se quitan en la misma transacción que las
# crea, y solo si son de ella: las que ya existían no se tocan.
solo_admin() { # psql…
  sed "s/^COMMIT;\$/DELETE FROM usuario WHERE lower(email) IN ('john@uce.edu.ec', 'ana@gmail.com') AND xmin = pg_current_xact_id()::xid;\n&/" | "$@"
}
export -f solo_admin
contar_demo() { consulta "SELECT count(*) FROM usuario WHERE lower(email) IN ('john@uce.edu.ec', 'ana@gmail.com')"; }

cuentas() {
  local clave antes despues
  if [ "$CUENTA" != "$ADMIN" ]; then
    [ "$("${PSQL[@]}" -qAtX -v correo="$CUENTA" <<<"SELECT count(*) FROM usuario WHERE lower(email) = lower(:'correo')
      AND rol = 'SUPER_ADMIN' AND activo AND email_verificado")" = 1 ] ||
      { echo "$CUENTA no es un administrador activo y verificado." >&2; return 1; }
    echo "$CUENTA ya es el administrador; no se crean cuentas."
    return 0
  fi
  clave="$(clave_admin)" || { echo "No se pudo leer la clave del administrador." >&2; return 1; }
  [ -n "$clave" ] || { echo "Falta SEED_ADMIN_PASSWORD en las claves de Core: sin ella el administrador no podría entrar." >&2; return 1; }
  if [ "${CUENTAS_PRUEBA:-si}" != no ]; then
    SEED_ADMIN_PASSWORD="$clave" "$BACKEND/scripts/cuentas-de-prueba.sh" "${PSQL[@]}"
    return
  fi
  antes="$(contar_demo)" || return 1
  SEED_ADMIN_PASSWORD="$clave" "$BACKEND/scripts/cuentas-de-prueba.sh" solo_admin "${PSQL[@]}" || return 1
  despues="$(contar_demo)" || return 1
  [ "$despues" -le "$antes" ] || { echo "Se crearon John y Ana aunque se pidió que no. Bórrelas o cambie su clave." >&2; return 1; }
  echo "CUENTAS_PRUEBA=no: John y Ana no quedan creadas en esta carga. Si ya existían, siguen igual."
}
catalogo() { "$BACKEND/scripts/cargar-catalogo.sh" "${PSQL[@]}"; }
ejemplos() { "$BACKEND/scripts/cargar-ejemplos.sh" "$CUENTA" "${PSQL[@]}"; }

obligatorio() { # paso
  local motivo=""
  case "$1" in
    cuentas) motivo=" Sin administrador nadie gestiona el sistema." ;;
    catalogo) motivo=" Sin él no hay insumos ni plantillas de APU, ni se pueden cargar los ejemplos." ;;
  esac
  echo
  echo "== $1"
  "$1" && return
  cat >&2 <<FIN

ERROR: falló el paso «$1».$motivo
  Repita solo este paso:  $(orden "$1")
FIN
  [ "$PASO" != todo ] || echo "  O todos, sin duplicar nada:  $(orden)" >&2
  exit 1
}

resumen() {
  echo
  echo "== Datos en la base"
  consulta "SELECT 'Cuentas: ' || coalesce(string_agg(email, ', ' ORDER BY id), 'ninguna') FROM usuario
      WHERE rol = 'SUPER_ADMIN' OR lower(email) IN ('john@uce.edu.ec', 'ana@gmail.com')
    UNION ALL SELECT 'Bases centrales: ' || count(DISTINCT b.id) || ', con ' || count(i.id) || ' insumos'
      FROM base_insumos b LEFT JOIN insumo i ON i.base_id = b.id WHERE b.tipo = 'CENTRAL'
    UNION ALL SELECT 'Plantillas de APU del sistema: ' || count(*) FROM plantilla_apu WHERE tipo = 'SISTEMA'
    UNION ALL SELECT 'Proyectos de ejemplo: ' || count(*) FROM proyecto WHERE disponible_para_copiar"
}

declare -A ORIGINAL
for v in BACKEND_DIR CONTEXTO NAMESPACE CUENTAS_PRUEBA EJEMPLOS CUENTA_ADMIN; do ORIGINAL[$v]="${!v:-}"; done
[ "$BASE" = propuestas ] || ORIGINAL[BASE]="$BASE"

[ -n "${BACKEND_DIR:-}" ] || [ -e apps/backend/.git ] || git submodule update --init apps/backend
for s in cuentas-de-prueba cargar-catalogo cargar-ejemplos; do
  [ -f "$BACKEND/scripts/$s.sh" ] || {
    echo "$BACKEND no trae scripts/$s.sh: es anterior a esta forma de cargar los datos." >&2
    echo "Avance el submódulo apps/backend o indique otra copia con BACKEND_DIR=ruta." >&2
    exit 1
  }
done

if [ "$PASO" = revisar ]; then
  case "$(estado_base)" in
    distinta) explicar_base_distinta; exit 1 ;;
    al-dia) echo "La base corresponde a esta versión." ;;
    pendiente) echo "La base está vacía o le faltan migraciones: las aplica Core al arrancar." ;;
    *) echo "No hay una base en marcha que revisar." ;;
  esac
  exit 0
fi

esperar_esquema || exit 1
case "$PASO" in
  todo)
    obligatorio cuentas
    obligatorio catalogo
    echo
    echo "== ejemplos"
    if [ "${EJEMPLOS:-si}" = no ]; then
      echo "EJEMPLOS=no: no se cargan."
    elif ! ejemplos; then
      echo "AVISO: los proyectos de ejemplo no se cargaron. La aplicación funciona igual." >&2
      echo "  Para repetir solo este paso:  $(orden ejemplos)" >&2
    fi
    ;;
  *) obligatorio "$PASO" ;;
esac
resumen
