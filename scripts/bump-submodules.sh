#!/usr/bin/env bash
# Avanza los submódulos a la rama de .gitmodules (main por defecto), pone sus commits como
# etiquetas en compose.yaml y en el overlay de OpenShift, y hace el commit.
# Uso: scripts/bump-submodules.sh [-y|--yes]   (-y = no interactivo)
set -euo pipefail
cd "$(dirname "$0")/.."
yes=0; [[ "${1:-}" == "-y" || "${1:-}" == "--yes" ]] && yes=1
OPENSHIFT=k8s/overlays/openshift/kustomization.yaml
# sed que pone las etiquetas $1 (backend) y $2 (web) en cualquiera de los dos archivos.
etiquetas() {
  echo "s/\\\$\\{ETIQUETA_BACKEND:-[0-9a-f]+\\}/\${ETIQUETA_BACKEND:-$1}/; s/\\\$\\{ETIQUETA_WEB:-[0-9a-f]+\\}/\${ETIQUETA_WEB:-$2}/"
  echo "/propuestas\/(core|documentos),/s/newTag: \"[^\"]*\"/newTag: \"$1\"/; /propuestas\/web,/s/newTag: \"[^\"]*\"/newTag: \"$2\"/"
}
# El commit lleva estos dos archivos enteros: si tienen algo sin confirmar además de las etiquetas, no es suyo.
for f in compose.yaml "$OPENSHIFT"; do
  if ! cmp -s <(git show "HEAD:$f" | sed -E "$(etiquetas 0 0)") <(sed -E "$(etiquetas 0 0)" "$f"); then
    echo "$f tiene cambios sin confirmar que no son las etiquetas. Confírmelos o descártelos antes de repetir." >&2
    exit 1
  fi
done
git submodule update --init
git submodule update --remote apps/backend apps/frontend
git submodule summary
back=$(git -C apps/backend rev-parse --short=7 HEAD)
web=$(git -C apps/frontend rev-parse --short=7 HEAD)
nuevas=$(etiquetas "$back" "$web")
# Los submódulos pueden estar ya al día, avanzados a mano, y las etiquetas no, o estar cambiadas pero sin confirmar.
if git diff --quiet HEAD -- apps/backend apps/frontend compose.yaml "$OPENSHIFT" &&
  sed -E "$nuevas" compose.yaml | cmp -s - compose.yaml &&
  sed -E "$nuevas" "$OPENSHIFT" | cmp -s - "$OPENSHIFT"; then
  echo "Nada que actualizar."
  exit 0
fi
echo "Etiquetas: core y documentos $back, web $web."
if [[ $yes -eq 0 ]]; then
  read -r -p "¿Commitear este cambio? [y/N] " a
  [[ "$a" =~ ^[yY]$ ]] || { echo "Cancelado (si los submódulos avanzaron, quedan modificados; git submodule update para revertir)."; exit 1; }
fi
sed -i -E "$nuevas" compose.yaml "$OPENSHIFT"
# Con las rutas, lo que hubiera preparado de otros archivos no entra en el commit.
git commit -m "chore(release): submódulos (core y documentos $back, web $web)" -- apps/backend apps/frontend compose.yaml "$OPENSHIFT"
echo "Listo. Al publicarlo en main, release.yml construye las tres imágenes. Espere a que termine antes de scripts/openshift-up.sh."
