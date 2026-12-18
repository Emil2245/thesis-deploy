#!/usr/bin/env bash
# Revisa sin clúster lo que despliega k3d: render de Kustomize, esquemas de Kubernetes 1.37.1
# en modo estricto, Trivy (HIGH y CRITICAL) y la sintaxis de los scripts.
# Lo antiguo (k8s/propuestas, k8s/platform, OpenTofu) se revisa con scripts/validate-antiguo.sh
# hasta que se retire.
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH"
cd "$(dirname "$0")/.."
K8S_VERSION=1.37.1
for c in kubectl kubeconform trivy; do
  command -v "$c" >/dev/null || { echo "Falta $c." >&2; exit 1; }
done
SALIDA="$(mktemp -d)"
trap 'rm -rf "$SALIDA"' EXIT

for k in k8s/base k8s/overlays/local; do
  f="$SALIDA/${k//\//-}.yaml"
  echo "== $k"
  kubectl kustomize "$k" > "$f"
  # Sin -ignore-missing-schemas: todos los objetos son de Kubernetes, sin CRD.
  kubeconform -strict -summary -kubernetes-version "$K8S_VERSION" "$f"
  # Trivy no acepta varios objetivos a la vez: un archivo por llamada.
  trivy config --quiet --severity HIGH,CRITICAL --exit-code 1 "$f"
done

echo "== scripts"
mapfile -t SCRIPTS < <(find scripts tests -name '*.sh' | sort)
for s in "${SCRIPTS[@]}"; do bash -n "$s"; done
echo "bash -n: ${#SCRIPTS[@]} scripts sin errores de sintaxis"
if command -v shellcheck >/dev/null; then
  shellcheck "${SCRIPTS[@]}"
else
  echo "shellcheck no está instalado: se omite."
fi
