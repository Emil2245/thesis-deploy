#!/usr/bin/env bash
# Despliega todo en el OpenShift Developer Sandbox con las imágenes publicadas en GHCR.
# Usa la sesión y el proyecto activos de `oc` (oc login ... ; oc project <usuario>-dev).
# Se puede repetir sin perder datos: los Secrets existentes no se tocan.
#   scripts/openshift-up.sh
#   BACKEND_DIR=ruta                   otra copia del backend, de la misma versión que las imágenes (por defecto, apps/backend)
#   CUENTAS_PRUEBA=si / EJEMPLOS=no    con John y Ana, de clave pública / sin proyectos de ejemplo (scripts/datos.sh)
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"
cd "$(dirname "$0")/.."
OVERLAY=k8s/overlays/openshift

for c in oc jq openssl curl; do
  command -v "$c" >/dev/null || { echo "Falta $c." >&2; exit 1; }
done
oc whoami >/dev/null 2>&1 || { echo "No hay sesión de oc. Copie el «oc login» de la consola del Sandbox." >&2; exit 1; }
# El contexto y el proyecto se fijan aquí: cambiar de sesión a mitad del despliegue no lo desvía.
export CONTEXTO="${CONTEXTO:-$(oc config current-context)}"
export NAMESPACE="${NAMESPACE:-$(oc --context "$CONTEXTO" project -q)}"
unset BASE
proyecto="$NAMESPACE"
oc() { command oc --context "$CONTEXTO" -n "$NAMESPACE" "$@"; }
OC="oc --context $CONTEXTO -n $NAMESPACE"

# El dominio de las Routes sale de la consola (console-openshift-console.apps.<clúster>); el usuario
# no puede leer la configuración del ingress del clúster.
consola="$(oc whoami --show-console)"
dominio="${consola#https://console-openshift-console.}"
[ "$dominio" != "$consola" ] || { echo "No se pudo deducir el dominio desde $consola." >&2; exit 1; }
HOST="propuestas-$proyecto.$dominio"
cat > "$OVERLAY/parametros.env" <<FIN
# Lo escribe scripts/openshift-up.sh a partir de la consola del Sandbox activo en \`oc\`.
HOST=$HOST
URL=https://$HOST
MAIL_FROM=no-responder@$HOST
FIN
echo "Proyecto $proyecto; aplicación en https://$HOST"

# Una base de otra versión impediría arrancar a Core. Si los pods estaban apagados, se mira de nuevo más abajo.
export ETIQUETA_CORE
ETIQUETA_CORE="$(sed -n 's/.*propuestas\/core,.*newTag: "\(.*\)".*/\1/p' "$OVERLAY/kustomization.yaml")"
scripts/datos.sh openshift revisar
scripts/secretos.sh openshift

# Un Job no se modifica: se borra y se vuelve a lanzar, y su resultado es siempre el mismo.
oc delete job rustfs-init --ignore-not-found --wait
oc apply -k "$OVERLAY"

for r in statefulset/postgres deployment/rustfs deployment/prometheus deployment/mailpit \
         deployment/documentos deployment/core deployment/web; do
  oc rollout status "$r" --timeout=900s
  [ "$r" != statefulset/postgres ] || scripts/datos.sh openshift revisar
done
oc wait --for=condition=Complete job/rustfs-init --timeout=300s

APP="https://$HOST"
for ruta in / /api/v1/config/display; do
  curl -sf -o /dev/null --retry 30 --retry-delay 2 --retry-all-errors "$APP$ruta" ||
    { echo "La aplicación no responde en $APP$ruta." >&2; exit 1; }
done
scripts/datos.sh openshift

echo
oc get pods -o wide
cat <<FIN

Aplicación lista en $APP
  Administrador: admin@uce.edu.ec. Su clave, si no la cambió ni regeneró los Secrets:
    $OC get secret core -o jsonpath='{.data.SEED_ADMIN_PASSWORD}' | base64 -d; echo
  Prometheus: $OC port-forward svc/prometheus 29090:9090  y abrir http://localhost:29090/targets
  Mailpit:    $OC port-forward svc/mailpit 28025:8025     y abrir http://localhost:28025
  El Sandbox apaga los pods a las 12 h: scripts/openshift-up.sh los vuelve a encender.
FIN
