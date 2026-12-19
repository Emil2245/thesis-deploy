#!/usr/bin/env bash
# Crea el clúster k3d «propuestas», o lo arranca si ya existe. Añade su contexto a
# ~/.kube/config sin cambiar el contexto activo.
#   PUERTO=18080 scripts/cluster-up.sh   otro puerto del equipo (por defecto 8090;
#                                        el 8080 lo usan otros proyectos)
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH" KUBECONFIG="$HOME/.kube/config"
PUERTO="${PUERTO:-8090}"
CLUSTER=propuestas
IMAGEN=rancher/k3s:v1.37.1-k3s1@sha256:ca7f37d993d82ef0dcdcfecb2e0e2618ea541dbaffc620c8cedebe01a82acd0d

for c in docker k3d kubectl jq; do
  command -v "$c" >/dev/null || { echo "Falta $c." >&2; exit 1; }
done
docker info >/dev/null 2>&1 || { echo "Docker no responde." >&2; exit 1; }

activo() { kubectl config current-context 2>/dev/null || true; }
antes="$(activo)"

if k3d cluster list -o json | jq -e --arg c "$CLUSTER" 'any(.[]; .name == $c)' >/dev/null; then
  echo "El clúster $CLUSTER ya existe."
  # El puerto se fija al crear el clúster; si no coincide, hay que recrearlo.
  actual="$(docker inspect "k3d-$CLUSTER-serverlb" \
    --format '{{range $p, $b := .HostConfig.PortBindings}}{{if eq $p "80/tcp"}}{{(index $b 0).HostPort}}{{end}}{{end}}')"
  if [ "$actual" != "$PUERTO" ]; then
    echo "El clúster usa el puerto ${actual:-desconocido}, no el $PUERTO. Recréelo: scripts/cluster-down.sh y luego este script." >&2
    exit 1
  fi
  k3d cluster start "$CLUSTER" --wait --timeout 180s
  k3d kubeconfig merge "$CLUSTER" --kubeconfig-merge-default --kubeconfig-switch-context=false >/dev/null
else
  if (exec 3<>"/dev/tcp/127.0.0.1/$PUERTO") 2>/dev/null; then
    echo "El puerto $PUERTO ya está ocupado. Libérelo o use otro: PUERTO=18080 $0" >&2
    exit 1
  fi
  k3d cluster create "$CLUSTER" --image "$IMAGEN" --servers 1 --agents 2 \
    --port "127.0.0.1:$PUERTO:80@loadbalancer" --api-port 127.0.0.1:random \
    --kubeconfig-update-default --kubeconfig-switch-context=false --wait --timeout 180s
fi

kubectl config get-contexts "k3d-$CLUSTER" >/dev/null
[ "$(activo)" = "$antes" ] || { echo "El contexto activo cambió: era «$antes»." >&2; exit 1; }
kubectl --context "k3d-$CLUSTER" wait --for=condition=Ready nodes --all --timeout=180s
echo "Clúster listo. Contexto k3d-$CLUSTER añadido; el activo sigue siendo «${antes:-ninguno}»."
