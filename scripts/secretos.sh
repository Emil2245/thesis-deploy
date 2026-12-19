#!/usr/bin/env bash
# Genera las claves de la plataforma y las guarda solo en el clúster, un Secret por consumidor.
# No imprime valores ni deja archivos. Si los Secrets ya existen, no cambia nada.
#   scripts/secretos.sh             k3d (contexto k3d-propuestas, namespace propuestas)
#   scripts/secretos.sh openshift   proyecto activo de `oc` (lo usa scripts/openshift-up.sh)
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"
cd "$(dirname "$0")/.."
CONSUMIDORES=(postgres rustfs rustfs-init core documentos)

if [ "${1:-local}" = openshift ]; then
  K=(oc)
else
  export KUBECONFIG="$HOME/.kube/config"
  K=(kubectl --context k3d-propuestas -n propuestas)
  "${K[@]}" apply -f k8s/overlays/local/namespace.yaml >/dev/null
fi

existentes="$("${K[@]}" get secret "${CONSUMIDORES[@]}" --ignore-not-found -o name | wc -l)"
if [ "$existentes" -eq "${#CONSUMIDORES[@]}" ]; then
  echo "Los Secrets ya existen; no se tocan."
  exit 0
elif [ "$existentes" -gt 0 ]; then
  # Comparten claves entre sí: crear solo los que faltan los dejaría desparejados.
  echo "Solo existen $existentes de ${#CONSUMIDORES[@]} Secrets (${CONSUMIDORES[*]})." >&2
  cat >&2 <<FIN
Para generarlos todos de nuevo sin perder datos (las cuentas sembradas ya creadas conservan su clave anterior):
  ${K[*]} delete secret ${CONSUMIDORES[*]} --ignore-not-found
  scripts/secretos.sh ${1:-}
  ${K[*]} rollout restart statefulset,deployment
  scripts/plataforma-up.sh
FIN
  exit 1
fi

clave() { openssl rand -hex 20; }
# Las cuentas sembradas exigen 8 caracteres con letra y número.
clave_usuario() { echo "a1$(openssl rand -hex 10)"; }
privada() { openssl genpkey -quiet -algorithm RSA -pkeyopt rsa_keygen_bits:2048; }
publica() { printf '%s\n' "$1" | openssl pkey -pubout; }

# Los valores pasan a jq por el entorno y a kubectl por la entrada estándar, nunca como argumentos.
BD="$(clave)" ADMIN="$(clave)" S3_CORE="$(clave)" S3_DOCUMENTOS="$(clave)"
SEED_ADMIN="$(clave_usuario)" SEED_JOHN="$(clave_usuario)" SEED_ANA="$(clave_usuario)"
JWT="$(privada)" JWT_SERVICIO="$(privada)"
JWT_PUB="$(publica "$JWT")" JWT_SERVICIO_PUB="$(publica "$JWT_SERVICIO")"
export BD ADMIN S3_CORE S3_DOCUMENTOS SEED_ADMIN SEED_JOHN SEED_ANA JWT JWT_PUB JWT_SERVICIO JWT_SERVICIO_PUB

jq -n '
def secreto($nombre; $datos): {
  apiVersion: "v1", kind: "Secret", type: "Opaque",
  metadata: {name: $nombre, labels: {"app.kubernetes.io/name": $nombre, "app.kubernetes.io/part-of": "propuestas"}},
  stringData: $datos
};
{apiVersion: "v1", kind: "List", items: [
  secreto("postgres"; {POSTGRESQL_PASSWORD: env.BD}),
  secreto("rustfs"; {RUSTFS_ACCESS_KEY: "propuestas-admin", RUSTFS_SECRET_KEY: env.ADMIN}),
  secreto("rustfs-init"; {
    ADMIN_ACCESS_KEY: "propuestas-admin", ADMIN_SECRET_KEY: env.ADMIN,
    CORE_ACCESS_KEY: "core", CORE_SECRET_KEY: env.S3_CORE,
    DOCUMENTOS_ACCESS_KEY: "documentos", DOCUMENTOS_SECRET_KEY: env.S3_DOCUMENTOS}),
  secreto("core"; {
    DB_PASSWORD: env.BD,
    AWS_ACCESS_KEY_ID: "core", AWS_SECRET_ACCESS_KEY: env.S3_CORE,
    SEED_ADMIN_PASSWORD: env.SEED_ADMIN, SEED_JOHN_PASSWORD: env.SEED_JOHN, SEED_ANA_PASSWORD: env.SEED_ANA,
    "privateKey.pem": env.JWT, "publicKey.pem": env.JWT_PUB, "service-privateKey.pem": env.JWT_SERVICIO}),
  secreto("documentos"; {
    AWS_ACCESS_KEY_ID: "documentos", AWS_SECRET_ACCESS_KEY: env.S3_DOCUMENTOS,
    "service-publicKey.pem": env.JWT_SERVICIO_PUB})
]}' | "${K[@]}" create -f -
