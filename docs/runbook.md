# Runbook (día 2)

Versión breve tras el recorte del 2026-12-18; se reescribe en E7. Todo con el contexto
`k3d-propuestas` (nunca el activo de `~/.kube/config`).

```bash
export PATH=$HOME/.local/bin:$PATH
K="kubectl --context k3d-propuestas -n propuestas"
```

- **Levantar o repetir**: `scripts/local-up.sh` (clúster, imágenes, claves, plataforma y aplicación).
- **Estado**: `$K get pods,hpa,pdb -o wide`
- **Registros**: `$K logs deploy/core --tail=100 -f` (también `deploy/documentos`, `deploy/web`, `statefulset/postgres`).
- **Base de datos**: `$K exec -it postgres-0 -- psql -U propuestas propuestas`
- **Prometheus**: `$K port-forward svc/prometheus <puerto libre>:9090` y abrir `/targets` (Core y Documentos en UP).
- **Mailpit**: `$K port-forward svc/mailpit <puerto libre>:8025`.
- **Nueva versión de la app**: commit en el backend o el frontend, `scripts/imagenes.sh` (etiqueta = commit corto)
  y `$K apply -k k8s/overlays/local` (o `scripts/local-up.sh`).
- **Volver atrás**: `git revert` del commit que cambió `k8s/overlays/local/imagenes/kustomization.yaml` y
  `kubectl --context k3d-propuestas apply -k k8s/overlays/local`.
- **Claves**: `scripts/secretos.sh` las crea una vez; para regenerarlas, las órdenes que imprime ese script.
- **Destruir**: `scripts/cluster-down.sh` (borra base, archivos y claves).
- **Reserva sin Kubernetes**: `docker compose up -d --wait` / `docker compose down -v` (ver README).

## Integración continua

**Qué hace fallar el build**
- `validate.yml` / `manifests`: `scripts/validate.sh` (Kustomize, kubeconform 1.37.1 estricto, Trivy config
  HIGH/CRITICAL, `bash -n` y shellcheck de los scripts, `docker compose config`).
- `release.yml`: Trivy de imagen con CRITICAL que tenga corrección disponible (`ignore-unfixed`) en
  `propuestas-core`, `propuestas-documentos` o `propuestas-web`. Solo publica desde `main` o etiquetas `v*`.

**Release:** `scripts/bump-submodules.sh` y publicar en `main`.

**Paquetes GHCR públicos (una vez, tras la primera release):** GitHub → Packages → paquete → Package settings →
Change visibility → Public.
