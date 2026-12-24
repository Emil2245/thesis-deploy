#!/usr/bin/env bash
# Levanta todo en la laptop con un comando: clúster, imágenes propias, claves, plataforma y
# aplicación (Core, Documentos y web). Se puede repetir.
#   PUERTO=18080 scripts/local-up.sh   otro puerto del equipo (por defecto 8090)
#   BACKEND_DIR / FRONTEND_DIR         otras copias de trabajo para las imágenes (por defecto, apps/*)
# Si no se indican y los submódulos apps/backend o apps/frontend están vacíos, los inicializa.
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH" KUBECONFIG="$HOME/.kube/config"
cd "$(dirname "$0")/.."
export PUERTO="${PUERTO:-8090}"
K=(kubectl --context k3d-propuestas -n propuestas)
APP="http://propuestas.localhost:$PUERTO"

faltan=()
for c in docker k3d kubectl jq openssl git curl; do
  command -v "$c" >/dev/null || faltan+=("$c")
done
[ "${#faltan[@]}" -eq 0 ] || { echo "Faltan: ${faltan[*]}." >&2; exit 1; }
docker info >/dev/null 2>&1 || { echo "Docker no responde." >&2; exit 1; }

# Un clon sin --recurse-submodules deja apps/* vacíos: se traen los commits fijados.
if { [ -z "${BACKEND_DIR:-}" ] && [ ! -e apps/backend/.git ]; } ||
   { [ -z "${FRONTEND_DIR:-}" ] && [ ! -e apps/frontend/.git ]; }; then
  echo "Inicializando los submódulos apps/backend y apps/frontend..."
  git submodule update --init ||
    { echo "No se pudieron traer los submódulos. Repita: git submodule update --init" >&2; exit 1; }
fi

# En reposo usa unos 2,5 GB; construir el backend pide bastante más.
libre="$(awk '/^MemAvailable:/ {print int($2 / 1024 / 1024)}' /proc/meminfo)"
if [ "$libre" -lt 3 ]; then
  echo "Solo hay $libre GB de memoria disponible; hacen falta al menos 3. Cierre algo y repita." >&2
  exit 1
elif [ "$libre" -lt 6 ]; then
  echo "Aviso: solo hay $libre GB de memoria disponible; construir las imágenes puede ir lento."
fi
if [ "$PUERTO" != 8090 ]; then
  echo "Aviso: los enlaces de los correos y CORS de k8s/overlays/local/core.yaml apuntan al puerto 8090."
fi

# Las imágenes van antes que los manifiestos: si no, los pods quedarían esperando una descarga
# que no existe.
scripts/cluster-up.sh
scripts/imagenes.sh
scripts/plataforma-up.sh

for d in core documentos web; do
  "${K[@]}" rollout status "deployment/$d" --timeout=600s
done
# El ingress tarda un momento en ver los pods nuevos.
for ruta in / /api/v1/config/display; do
  curl -sf -o /dev/null --retry 30 --retry-delay 2 --retry-all-errors "$APP$ruta" ||
    { echo "La aplicación no responde en $APP$ruta." >&2; exit 1; }
done
scripts/ejemplos.sh "${K[@]}"

echo
"${K[@]}" get pods -o wide
cat <<FIN

Aplicación lista en $APP
  Cuentas sembradas: admin@uce.edu.ec, john@uce.edu.ec y ana@gmail.com. Clave de admin:
    ${K[*]} get secret core -o jsonpath='{.data.SEED_ADMIN_PASSWORD}' | base64 -d; echo
  Prometheus: ${K[*]} port-forward svc/prometheus 29090:9090  y abrir http://localhost:29090/targets
  Mailpit:    ${K[*]} port-forward svc/mailpit 28025:8025     y abrir http://localhost:28025
FIN
