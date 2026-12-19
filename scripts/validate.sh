#!/usr/bin/env bash
# Revisa sin clúster lo que despliegan k3d y OpenShift: render de Kustomize, esquemas de Kubernetes 1.37.1
# en modo estricto, Trivy (HIGH y CRITICAL), la sintaxis de los scripts y, si hay Docker, el
# compose.yaml de reserva.
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"
cd "$(dirname "$0")/.."
K8S_VERSION=1.37.1
for c in kubectl kubeconform trivy; do
  command -v "$c" >/dev/null || { echo "Falta $c." >&2; exit 1; }
done
SALIDA="$(mktemp -d)"
trap 'rm -rf "$SALIDA"' EXIT

for k in k8s/base k8s/overlays/local k8s/overlays/openshift; do
  f="$SALIDA/${k//\//-}.yaml"
  echo "== $k"
  kubectl kustomize "$k" > "$f"
  # Sin -ignore-missing-schemas: todos los objetos son de Kubernetes. La única excepción es la
  # Route de OpenShift, que kubeconform no conoce y se omite por nombre.
  kubeconform -strict -summary -skip Route -kubernetes-version "$K8S_VERSION" "$f"
  # Trivy no acepta varios objetivos a la vez: un archivo por llamada.
  trivy config --quiet --severity HIGH,CRITICAL --exit-code 1 "$f"
done

echo "== scripts"
mapfile -t SCRIPTS < <(find scripts tests compose -name '*.sh' | sort)
for s in "${SCRIPTS[@]}"; do bash -n "$s"; done
echo "bash -n: ${#SCRIPTS[@]} scripts sin errores de sintaxis"
if command -v shellcheck >/dev/null; then
  shellcheck "${SCRIPTS[@]}"
elif command -v docker >/dev/null; then
  # Sin shellcheck instalado, la misma revisión que hace la CI con su imagen oficial.
  docker run --rm -v "$PWD:/mnt:ro" -w /mnt koalaman/shellcheck:v0.12.0 "${SCRIPTS[@]}"
else
  echo "shellcheck no está instalado: se omite."
fi

if command -v docker >/dev/null && docker compose version >/dev/null 2>&1; then
  echo "== compose.yaml"
  docker compose -f compose.yaml config -q
  echo "compose.yaml válido"
else
  echo "Docker Compose no está disponible: se omite compose.yaml."
fi
