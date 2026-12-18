#!/usr/bin/env bash
# Construye las tres imágenes propias, etiquetadas con el commit corto de su repositorio, las
# importa en el clúster k3d y comprueba que están en cada nodo. Deja las etiquetas en
# k8s/overlays/local/imagenes/kustomization.yaml. Si la imagen ya existe, no la reconstruye.
# Construye con --pull: las bases van fijadas por digest en cada Dockerfile y se piden al registro.
#   BACKEND_DIR=...  FRONTEND_DIR=...   otras copias de trabajo (por defecto, los submódulos apps/*)
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH" KUBECONFIG="$HOME/.kube/config"
cd "$(dirname "$0")/.."
BACKEND_DIR="${BACKEND_DIR:-$PWD/apps/backend}"
FRONTEND_DIR="${FRONTEND_DIR:-$PWD/apps/frontend}"
CLUSTER=propuestas
# Construir el backend compite con el trabajo del autor: baja prioridad y de una en una.
TURNO="${TURNO:-/tmp/propuestas-imagenes.lock}"

for c in docker k3d git jq; do
  command -v "$c" >/dev/null || { echo "Falta $c." >&2; exit 1; }
done

commit() { # repositorio; la etiqueta solo es honesta si no hay cambios sin confirmar
  [ -d "$1/.git" ] || [ -f "$1/.git" ] ||
    { echo "No es un repositorio: $1 (¿submódulos sin inicializar? git submodule update --init)" >&2; exit 1; }
  if [ -n "$(git -C "$1" status --porcelain --untracked-files=no)" ]; then
    echo "$1 tiene cambios sin confirmar; la etiqueta no reflejaría lo construido." >&2
    exit 1
  fi
  git -C "$1" rev-parse --short=7 HEAD
}
BACK="$(commit "$BACKEND_DIR")"
FRONT="$(commit "$FRONTEND_DIR")"

construir() { # imagen:etiqueta, contexto, Dockerfile
  if docker image inspect "$1" >/dev/null 2>&1; then
    echo "Ya existe $1."
    return
  fi
  echo "Construyendo $1..."
  local orden=(docker build --pull -t "$1" -f "$3" "$2")
  if command -v flock >/dev/null; then
    mkdir -p "$(dirname "$TURNO")"
    orden=(nice -n 19 flock "$TURNO" "${orden[@]}")
  fi
  "${orden[@]}"
}
IMAGENES=("propuestas/core:$BACK" "propuestas/documentos:$BACK" "propuestas/web:$FRONT")
construir "${IMAGENES[0]}" "$BACKEND_DIR" "$BACKEND_DIR/core/src/main/docker/Dockerfile"
construir "${IMAGENES[1]}" "$BACKEND_DIR" "$BACKEND_DIR/documentos/src/main/docker/Dockerfile"
construir "${IMAGENES[2]}" "$FRONTEND_DIR" "$FRONTEND_DIR/Dockerfile"

# El código de salida de k3d no basta (H14): se mira el almacén de cada nodo.
falta() { # nodo, imagen
  ! docker exec "$1" crictl images -o json |
    jq -e --arg i "docker.io/$2" 'any(.images[].repoTags[]?; . == $i)' >/dev/null
}
mapfile -t NODOS < <(docker ps --filter "label=k3d.cluster=$CLUSTER" --filter label=k3d.role --format '{{.Names}} {{.Label "k3d.role"}}' |
  awk '$2 == "server" || $2 == "agent" {print $1}')
[ "${#NODOS[@]}" -gt 0 ] || { echo "El clúster $CLUSTER no está encendido." >&2; exit 1; }
pendientes=()
for i in "${IMAGENES[@]}"; do
  for n in "${NODOS[@]}"; do
    if falta "$n" "$i"; then pendientes+=("$i"); break; fi
  done
done
if [ "${#pendientes[@]}" -gt 0 ]; then
  k3d image import -c "$CLUSTER" "${pendientes[@]}"
fi
for i in "${IMAGENES[@]}"; do
  for n in "${NODOS[@]}"; do
    if falta "$n" "$i"; then echo "La imagen $i no llegó al nodo $n." >&2; exit 1; fi
  done
done
echo "Imágenes presentes en ${#NODOS[@]} nodos: ${IMAGENES[*]}"

cat > k8s/overlays/local/imagenes/kustomization.yaml <<FIN
# Lo genera scripts/imagenes.sh: commit corto de cada repositorio.
apiVersion: kustomize.config.k8s.io/v1alpha1
kind: Component
images:
  - {name: propuestas/core, newTag: "$BACK"}
  - {name: propuestas/documentos, newTag: "$BACK"}
  - {name: propuestas/web, newTag: "$FRONT"}
FIN
