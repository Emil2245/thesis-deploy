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
#   CUENTAS_PRUEBA=si|no con John y Ana, cuya clave es pública, o solo el administrador (por defecto, si; en OpenShift, no)
#   EJEMPLOS=si|no       con los proyectos de ejemplo o sin ellos (por defecto, si)
#   CUENTA_ADMIN=correo  el administrador, si cambió de correo; debe existir ya
#   BACKEND_DIR=ruta     otra copia del backend (por defecto, apps/backend); debe ser la versión desplegada
#   ETIQUETA_CORE=commit la versión de Core que se va a desplegar (por defecto, la de la imagen ya desplegada)
#   ESPERA=segundos      cuánto esperar a que Core cree el esquema (por defecto, 180)
#   CONTEXTO, NAMESPACE, BASE    otro contexto o namespace (por defecto, k3d-propuestas o la sesión de oc) y otra base
#                        (los usan openshift-up.sh y tests/bruno.sh)
# Sale con error si faltan las cuentas o el catálogo. Los ejemplos son opcionales: si fallan, solo avisa.
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH" LC_ALL=C.UTF-8
cd "$(dirname "$0")/.."

uso() { sed -n '2,19p' "$0" >&2; exit 2; }
DESTINO="${1:-}" PASO="${2:-todo}"
BASE="${BASE:-propuestas}"
BACKEND="${BACKEND_DIR:-apps/backend}"
MIGRACIONES=core/src/main/resources/db/migration
ADMIN=admin@uce.edu.ec
CUENTA="${CUENTA_ADMIN:-$ADMIN}"

# Sin otro contexto, el de k3d está siempre en este archivo.
[ "$DESTINO" != k3d ] || [ -n "${CONTEXTO:-}" ] || export KUBECONFIG="$HOME/.kube/config"
case "$DESTINO" in
  k3d) K=(kubectl --context "${CONTEXTO:-k3d-propuestas}" -n "${NAMESPACE:-propuestas}") LEVANTAR="$PWD/scripts/local-up.sh" ;;
  openshift)
    CONTEXTO="${CONTEXTO:-$(oc config current-context)}"
    NAMESPACE="${NAMESPACE:-$(oc --context "$CONTEXTO" project -q)}"
    K=(oc --context "$CONTEXTO" -n "$NAMESPACE") LEVANTAR="$PWD/scripts/openshift-up.sh" ;;
  compose) K=(docker compose --project-directory "$PWD") LEVANTAR="$PWD/scripts/datos.sh compose" ;;
  *) uso ;;
esac
if [ "$DESTINO" = compose ]; then
  EXEC=("${K[@]}" exec -T postgres)
else
  EXEC=("${K[@]}" exec -i statefulset/postgres --)
fi
# Sin lock_timeout, una carga anterior que quedó abierta en el servidor bloquearía esta sin decir nada.
PSQL=("${EXEC[@]}" env PGOPTIONS="-c lock_timeout=30s" psql -U propuestas -d "$BASE")
case "$PASO" in todo | cuentas | catalogo | ejemplos | revisar) ;; *) uso ;; esac
for v in CUENTAS_PRUEBA EJEMPLOS; do
  case "${!v:-si}" in si | no) ;; *) echo "$v solo admite si o no." >&2; exit 2 ;; esac
done
CON_DEMO="${CUENTAS_PRUEBA:-$([ "$DESTINO" = openshift ] && echo no || echo si)}"

# Las variables con que se llamó, para repetir una orden igual.
variables() {
  local v
  for v in BACKEND_DIR FRONTEND_DIR PUERTO CONTEXTO NAMESPACE BASE CUENTAS_PRUEBA EJEMPLOS CUENTA_ADMIN; do
    [ "$v=${!v:-}" = BASE=propuestas ] || [ -z "${!v:-}" ] || printf '%s=%q ' "$v" "${!v}"
  done
}
orden() { echo "$(variables)$PWD/scripts/datos.sh $DESTINO${1:+ $1}"; } # paso (vacío: todo)
consulta() { "${PSQL[@]}" -qAtX -v ON_ERROR_STOP=1 -c "$1" </dev/null; }

# La misma suma que Flyway: CRC32 del archivo sin saltos de línea, con signo. gzip la deja al final.
suma() { tr -d '\r\n' <"$1" | gzip -c | tail -c 8 | od -An -td4 -N4 | tr -d ' '; }

# Compara el historial de Flyway con las migraciones del backend.
estado_base() { # -> sin-conexion, vacia, sin-historial, pendiente, nueva, distinta o al-dia
  local hay aplicadas esperadas f sobran faltan primera ultima
  hay="$(consulta "SELECT CASE WHEN to_regclass('flyway_schema_history') IS NOT NULL THEN 'historial'
    WHEN EXISTS (SELECT FROM pg_tables WHERE schemaname = current_schema()) THEN 'sin-historial' ELSE 'vacia' END" 2>/dev/null)" ||
    hay=sin-conexion
  [ "$hay" = historial ] || { echo "$hay"; return; }
  aplicadas="$(consulta "SELECT regexp_replace(script, '^.*/', '') || ' ' || coalesce(checksum, 0) FROM flyway_schema_history WHERE success" 2>/dev/null)" ||
    { echo sin-conexion; return; }
  esperadas="$(for f in "$BACKEND/$MIGRACIONES"/V*.sql; do echo "${f##*/} $(suma "$f")"; done)"
  sobran="$(comm -23 <(sort <<<"$aplicadas") <(sort <<<"$esperadas") | sed '/^$/d')"
  faltan="$(comm -13 <(sort <<<"$aplicadas") <(sort <<<"$esperadas"))"
  if [ -z "$sobran" ]; then
    [ -n "$faltan" ] && echo pendiente || echo al-dia
    return
  fi
  # Si solo sobran versiones mayores que la última local, Core arranca con la base: es más nueva.
  primera="$(sort -V <<<"$sobran" | head -n 1)" ultima="$(sort -V <<<"$esperadas" | tail -n 1)"
  primera="${primera%%__*}" ultima="${ultima%%__*}"
  if [ -z "$faltan" ] && [ "$primera" != "$ultima" ] && printf '%s\n' "$ultima" "$primera" | sort -VC; then
    echo nueva
  else
    echo distinta
  fi
}

# ¿Es el backend local la versión de Core? 0: sí; 1: no; 2: no se puede saber. Deja las dos en CORE y LOCAL.
misma_version() {
  if [ -n "${ETIQUETA_CORE:-}" ]; then
    CORE="$ETIQUETA_CORE"
  elif [ "$DESTINO" = compose ]; then
    CORE="$("${K[@]}" ps -a core --format '{{.Image}}' 2>/dev/null)" || CORE=""
  else
    CORE="$("${K[@]}" get deployment core -o jsonpath='{.spec.template.spec.containers[0].image}' 2>/dev/null)" || CORE=""
  fi
  CORE="${CORE##*:}"
  [[ $CORE =~ ^[0-9a-f]{7,40}$ ]] && [ -e "$BACKEND/.git" ] || return 2
  LOCAL="$(git -C "$BACKEND" rev-parse HEAD)" || return 2
  [ -z "$(git -C "$BACKEND" status --porcelain -- "$MIGRACIONES")" ] || return 2
  [[ $LOCAL == "$CORE"* ]]
}

# Dice si la base sirve. 0: sí; 1: no, y explica por qué; 2: todavía no hay esquema o no responde.
revisar() {
  local version=0 parar levantar
  levantar="$(variables)$LEVANTAR"
  ESTADO="$(estado_base)"
  [ "$ESTADO" != al-dia ] || return 0
  misma_version || version=$?
  if [ "$version" = 1 ]; then
    cat >&2 <<FIN
Core es de la versión $CORE (la etiqueta de su imagen) y $BACKEND, de la ${LOCAL:0:7}. Así no se puede saber si la base
sirve, y no se carga nada. Use BACKEND_DIR con una copia del backend en $CORE, o despliegue antes la ${LOCAL:0:7}.
FIN
    return 1
  fi
  case "$ESTADO" in
    vacia | pendiente | sin-conexion) return 2 ;;
    nueva)
      echo "La base «$BASE» es más nueva que $BACKEND: tiene migraciones que esa copia no trae. No se carga nada." >&2
      echo "Actualice la copia (git submodule update --init) o indique otra con BACKEND_DIR." >&2
      return 1 ;;
    sin-historial)
      echo "La base «$BASE» tiene tablas, pero no las creó Core: falta el historial de Flyway y Core no arrancará con ella." >&2
      echo "Compruebe qué contiene antes de hacer nada. No se carga nada." >&2
      return 1 ;;
  esac
  parar="${K[*]} scale deployment/core --replicas=0"
  [ "$DESTINO" != compose ] || { parar="${K[*]} stop core" levantar="${K[*]} up -d --wait && $levantar"; }
  echo "La base «$BASE» se creó con otras migraciones que las de $BACKEND: el Core de esa versión no arranca con ella." >&2
  [ "$version" = 0 ] || echo "No se pudo comprobar que $BACKEND sea la versión de Core que se despliega: compruébelo antes de seguir." >&2
  cat >&2 <<FIN
No se carga nada y no se ha borrado ningún dato. Para usar esa versión hay que crear la base de nuevo.
Estas órdenes guardan una copia y BORRAN todos los datos. Ejecútelas usted:
  ${EXEC[*]} pg_dump -U propuestas $BASE > copia-$(date +%Y%m%d-%H%M%S).sql &&
  $parar &&
  ${EXEC[*]} psql -U postgres -c 'DROP DATABASE $BASE WITH (FORCE)' -c 'CREATE DATABASE $BASE OWNER propuestas' &&
  $levantar
FIN
  return 1
}

esperar_esquema() {
  local fin=$((SECONDS + ${ESPERA:-180})) r avisado=""
  while :; do
    r=0
    revisar || r=$?
    [ "$r" = 2 ] || return "$r"
    [ "$SECONDS" -lt "$fin" ] || break
    [ -n "$avisado" ] || echo "Esperando a que Core cree el esquema..."
    avisado=1
    sleep 3
  done
  if [ "$ESTADO" = sin-conexion ]; then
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
# crea, y solo si nacieron en ella y llevan el identificador fijo de la semilla: las demás no se tocan.
export DEMO="public_id IN ('0192f6c4-7c8a-7abc-8000-000000001001', '0192f6c4-7c8a-7abc-8000-000000001002')"
solo_admin() { # psql…
  sed "s/^COMMIT;\$/DELETE FROM usuario WHERE $DEMO AND created_at = now();\n&/" | "$@"
}
export -f solo_admin
contar_demo() { consulta "SELECT count(*) FROM usuario WHERE $DEMO OR lower(email) IN ('john@uce.edu.ec', 'ana@gmail.com')"; }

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
  if [ "$CON_DEMO" = si ]; then
    SEED_ADMIN_PASSWORD="$clave" "$BACKEND/scripts/cuentas-de-prueba.sh" "${PSQL[@]}"
    return
  fi
  antes="$(contar_demo)" || return 1
  SEED_ADMIN_PASSWORD="$clave" "$BACKEND/scripts/cuentas-de-prueba.sh" solo_admin "${PSQL[@]}" || return 1
  despues="$(contar_demo)" || return 1
  [ "$despues" = "$antes" ] || {
    echo "El número de cuentas con el correo de John o Ana pasó de $antes a $despues durante la carga, y no debía cambiar." >&2
    echo "Mire de quién son antes de tocarlas: pueden ser de una persona que se registró." >&2
    return 1
  }
  echo "John y Ana no se crean (CUENTAS_PRUEBA=no)."
  [ "$antes" = 0 ] || echo "AVISO: ya había $antes con esos correos y siguen igual. Si conservan la clave pública, cualquiera puede entrar con ellas."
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

[ -n "${BACKEND_DIR:-}" ] || [ -e apps/backend/.git ] || git submodule update --init apps/backend
for s in cuentas-de-prueba cargar-catalogo cargar-ejemplos; do
  [ -f "$BACKEND/scripts/$s.sh" ] || {
    echo "$BACKEND no trae scripts/$s.sh: es anterior a esta forma de cargar los datos." >&2
    echo "Actualice el submódulo (git submodule update --init) o indique otra copia con BACKEND_DIR=ruta." >&2
    exit 1
  }
done

if [ "$PASO" = revisar ]; then
  r=0
  revisar || r=$?
  case "$r $ESTADO" in
    0*) echo "La base corresponde a esta versión." ;;
    2*sin-conexion) echo "No hay una base en marcha que revisar." ;;
    2*) echo "La base está vacía o le faltan migraciones: las aplica Core al arrancar." ;;
    *) exit 1 ;;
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
