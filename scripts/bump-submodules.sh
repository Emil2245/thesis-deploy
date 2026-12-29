#!/usr/bin/env bash
# Avanza los submódulos a la rama de .gitmodules (main por defecto), pone sus commits como
# etiquetas en compose.yaml y en el overlay de OpenShift, y hace el commit.
# Uso: scripts/bump-submodules.sh [-y|--yes]   (-y = no interactivo)
set -euo pipefail
cd "$(dirname "$0")/.."
yes=0; [[ "${1:-}" == "-y" || "${1:-}" == "--yes" ]] && yes=1
git submodule update --init
git submodule update --remote apps/backend apps/frontend
git submodule summary
back=$(git -C apps/backend rev-parse --short=7 HEAD)
web=$(git -C apps/frontend rev-parse --short=7 HEAD)
OPENSHIFT=k8s/overlays/openshift/kustomization.yaml
EN_COMPOSE="s/\\\$\\{ETIQUETA_BACKEND:-[0-9a-f]+\\}/\${ETIQUETA_BACKEND:-$back}/; s/\\\$\\{ETIQUETA_WEB:-[0-9a-f]+\\}/\${ETIQUETA_WEB:-$web}/"
EN_OPENSHIFT="/propuestas\/(core|documentos),/s/newTag: \"[^\"]*\"/newTag: \"$back\"/; /propuestas\/web,/s/newTag: \"[^\"]*\"/newTag: \"$web\"/"
# Los submódulos pueden estar ya al día, avanzados a mano, y las etiquetas no, o estar cambiadas pero sin confirmar.
if git diff --quiet HEAD -- apps/backend apps/frontend compose.yaml "$OPENSHIFT" &&
  sed -E "$EN_COMPOSE" compose.yaml | cmp -s - compose.yaml &&
  sed -E "$EN_OPENSHIFT" "$OPENSHIFT" | cmp -s - "$OPENSHIFT"; then
  echo "Nada que actualizar."
  exit 0
fi
echo "Etiquetas: core y documentos $back, web $web."
if [[ $yes -eq 0 ]]; then
  read -r -p "¿Commitear este cambio? [y/N] " a
  [[ "$a" =~ ^[yY]$ ]] || { echo "Cancelado (si los submódulos avanzaron, quedan modificados; git submodule update para revertir)."; exit 1; }
fi
sed -i -E "$EN_COMPOSE" compose.yaml
sed -i -E "$EN_OPENSHIFT" "$OPENSHIFT"
git add apps/backend apps/frontend compose.yaml "$OPENSHIFT"
git commit -m "chore(release): submódulos (core y documentos $back, web $web)"
echo "Listo. Al publicarlo en main, release.yml construye las tres imágenes. Espere a que termine antes de scripts/openshift-up.sh."
