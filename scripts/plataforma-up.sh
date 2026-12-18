#!/usr/bin/env bash
# Levanta la plataforma local: clúster, claves, PostgreSQL, RustFS, Prometheus y Mailpit.
# El overlay incluye también Core, Documentos y web: sus imágenes las importa scripts/imagenes.sh
# (scripts/local-up.sh hace las dos cosas en orden).
# Se puede repetir. PUERTO cambia el puerto del equipo (por defecto 8090).
set -euo pipefail
export PATH="$HOME/.local/bin:$PATH" KUBECONFIG="$HOME/.kube/config"
cd "$(dirname "$0")/.."
K=(kubectl --context k3d-propuestas -n propuestas)

scripts/cluster-up.sh
scripts/secretos.sh

# Un Job no se modifica: se borra y se vuelve a lanzar, y su resultado es siempre el mismo.
"${K[@]}" delete job rustfs-init --ignore-not-found --wait
"${K[@]}" apply -k k8s/overlays/local

for r in statefulset/postgres deployment/rustfs deployment/prometheus deployment/mailpit; do
  "${K[@]}" rollout status "$r" --timeout=600s
done
"${K[@]}" wait --for=condition=Complete job/rustfs-init --timeout=300s

echo
"${K[@]}" get pods -o wide
cat <<FIN

Plataforma lista. Prometheus y Mailpit se abren con:
  ${K[*]} port-forward svc/prometheus 9090
  ${K[*]} port-forward svc/mailpit 8025
FIN
