#!/usr/bin/env bash
# Borra el clúster k3d «propuestas» y su contexto. Se pierden la base de datos, los
# archivos y las claves. Con -y no pregunta.
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH" KUBECONFIG="$HOME/.kube/config"
CLUSTER=propuestas

echo "Se borrará el clúster $CLUSTER con TODOS sus datos: base, archivos y claves."
if [ "${1:-}" != -y ]; then
  read -rp "¿Continuar? [s/N] " r
  [[ "$r" == [sS] ]] || { echo "Cancelado."; exit 1; }
fi
k3d cluster delete "$CLUSTER"
