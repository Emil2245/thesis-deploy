#!/usr/bin/env bash
# Carga los proyectos de ejemplo del backend en la cuenta del administrador. Se puede repetir: no
# duplica ni pisa nada. La aplicación funciona sin ellos, así que un fallo solo avisa.
#   scripts/ejemplos.sh kubectl --context k3d-propuestas -n propuestas
#   scripts/ejemplos.sh oc
#   BACKEND_DIR    otra copia del backend (por defecto, apps/backend)
#   EJEMPLOS=no    no carga nada
#   CUENTA_ADMIN   correo del administrador (por defecto, admin@uce.edu.ec)
set -euo pipefail
cd "$(dirname "$0")/.."
[ $# -gt 0 ] || { echo "Falta la orden: kubectl … u oc." >&2; exit 2; }
[ "${EJEMPLOS:-si}" != no ] || exit 0

BACKEND="${BACKEND_DIR:-apps/backend}"
[ -n "${BACKEND_DIR:-}" ] || [ -e apps/backend/.git ] || git submodule update --init apps/backend || true
CARGAR="$BACKEND/scripts/cargar-ejemplos.sh"
[ -f "$CARGAR" ] || { echo "Aviso: $BACKEND no trae los proyectos de ejemplo; no se cargan." >&2; exit 0; }

"$CARGAR" "${CUENTA_ADMIN:-admin@uce.edu.ec}" \
  "$@" exec -i statefulset/postgres -- psql -U propuestas -d propuestas ||
  echo "Aviso: los proyectos de ejemplo no se cargaron. La aplicación funciona igual." >&2
