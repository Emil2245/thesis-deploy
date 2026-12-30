#!/usr/bin/env bash
# Prueba scripts/bump-submodules.sh con repositorios de juguete en un directorio temporal. No usa la red.
# Uso: tests/bump-submodules.sh
set -euo pipefail
RAIZ="$(cd "$(dirname "$0")/.." && pwd)"
T="$(mktemp -d)"
trap 'rm -rf "$T"' EXIT
export GIT_CONFIG_GLOBAL="$T/gitconfig" GIT_CONFIG_SYSTEM=/dev/null
git config --global user.name Prueba
git config --global user.email prueba@example.invalid
git config --global init.defaultBranch main
git config --global protocol.file.allow always
OPENSHIFT=k8s/overlays/openshift/kustomization.yaml

fallar() { echo "FALLA: $1" >&2; cat "$T/salida" >&2; exit 1; }
avanzar() { git -C "$T/$1" commit -q --allow-empty -m "$RANDOM"; }
bump() { scripts/bump-submodules.sh -y > "$T/salida" 2>&1; }
commits() { git rev-list --count HEAD; }

for r in backend frontend; do git init -q "$T/$r"; avanzar "$r"; done
git init -q "$T/deploy"
cd "$T/deploy"
mkdir -p scripts "$(dirname "$OPENSHIFT")"
cp "$RAIZ/scripts/bump-submodules.sh" scripts/
cp "$RAIZ/compose.yaml" .
cp "$RAIZ/$OPENSHIFT" "$OPENSHIFT"
echo uno > otro.txt
for r in backend frontend; do git submodule --quiet add -b main "$T/$r" "apps/$r" 2> /dev/null; done
git add . && git commit -qm inicio

echo "== avanza los submódulos y las etiquetas"
avanzar backend; avanzar frontend
bump || fallar "no terminó bien"
back=$(git -C apps/backend rev-parse --short=7 HEAD); web=$(git -C apps/frontend rev-parse --short=7 HEAD)
[[ "$back" == "$(git -C "$T/backend" rev-parse --short=7 HEAD)" ]] || fallar "no avanzó el backend"
{ grep -qF "ETIQUETA_BACKEND:-$back}" compose.yaml && grep -qF "ETIQUETA_WEB:-$web}" compose.yaml; } || fallar "etiquetas de compose.yaml"
[[ "$(grep -c "newTag: \"$back\"" "$OPENSHIFT") $(grep -c "newTag: \"$web\"" "$OPENSHIFT")" == "2 1" ]] || fallar "etiquetas del overlay"
[[ -z "$(git status --porcelain)" ]] || fallar "quedó algo sin confirmar"

echo "== al repetir, nada que actualizar"
antes=$(commits); bump || fallar "no terminó bien"
{ grep -q "Nada que actualizar" "$T/salida" && [[ "$(commits)" == "$antes" ]]; } || fallar "hizo un commit de más"

echo "== etiquetas pendientes tras un commit que falló, con otro archivo preparado"
avanzar backend
printf '#!/bin/sh\nexit 1\n' > .git/hooks/pre-commit; chmod +x .git/hooks/pre-commit
bump && fallar "debía fallar"
rm .git/hooks/pre-commit
echo dos > otro.txt; git add otro.txt
bump || fallar "no confirmó lo pendiente"
[[ "$(git status --porcelain)" == "M  otro.txt" ]] || fallar "confirmó lo ajeno o dejó algo pendiente"
git reset -q --hard

for f in compose.yaml "$OPENSHIFT"; do
  echo "== con un cambio ajeno en $f, para"
  avanzar backend
  echo "# ajeno" >> "$f"
  antes=$(commits)
  bump && fallar "debía parar"
  { grep -qF "$f tiene cambios" "$T/salida" && [[ "$(commits)" == "$antes" ]]; } || fallar "no lo dijo o hizo el commit"
  [[ "$(git status --porcelain)" == " M $f" ]] || fallar "tocó algo antes de parar"
  git checkout -q -- "$f"
  bump || fallar "sin el cambio ajeno debía seguir"
done
echo "bump-submodules: todo bien"
