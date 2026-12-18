# thesis-deploy

Despliegue de la plataforma de propuestas técnico-económicas como microservicios (Core, Documentos
y web) sobre Kubernetes. Fija las versiones de la aplicación con **submódulos git** y describe el
despliegue con **Kustomize**. Entorno local: **k3d**; reserva sin Kubernetes: **Docker Compose**.

```
apps/backend, apps/frontend   submódulos (thesis-back-quarkus, thesis-front-react)
k8s/base/                     Core, Documentos, web, PostgreSQL, RustFS (y su preparación), Prometheus, ingress y NetworkPolicy
k8s/overlays/local/           k3d: imágenes locales, Mailpit, UID arbitrario, Core de 2 a 4 réplicas
compose.yaml, compose/        reserva con Docker Compose (claves generadas en un contenedor y proxy de entrada)
scripts/                      cluster-up, cluster-down, secretos, plataforma-up, imagenes, local-up, validate, bump-submodules
tests/                        aplicacion, plataforma, e2e-export, fallos-parciales, bruno, security-scans, run-hpa, resiliencia, exportaciones; lib/ y load/ (k6)
.github/workflows/            validate.yml (PR y main), release.yml (imágenes a GHCR desde main o etiquetas)
docs/                         decisiones.md, runbook.md, evidencias/ (corridas verificadas; índice en evidencias/README.md)
```

## Microservicios en k3d

Core (2 a 6 réplicas en la base; 2 a 4 en la laptop), Documentos y web, con PostgreSQL, RustFS,
Prometheus y Mailpit, en un clúster k3d. Aplicación en http://propuestas.localhost:8090 (`/api` va a
Core y `/` a la web; Documentos, RustFS, `/q` y las métricas no se publican). Requiere Docker, k3d,
kubectl, jq, openssl, git y curl, y unos 3 GB de memoria libre.

```bash
scripts/local-up.sh             # todo con un comando: clúster, imágenes, claves, plataforma y aplicación; se puede repetir
tests/aplicacion.sh             # pods, migraciones, rutas del ingress, inicio de sesión, red y Prometheus
tests/plataforma.sh             # permisos, red, datos y métricas de la plataforma; reinicia PostgreSQL y RustFS
tests/e2e-export.sh             # exportación de punta a punta: 8 formatos con ticket de un solo uso
tests/fallos-parciales.sh       # Documentos o RustFS a 0: Core sigue y responde 503 claro
tests/bruno.sh                  # colección Bruno del backend contra una base desechable
tests/security-scans.sh         # Trivy de las imágenes en uso y Pod Security «restricted» en seco
scripts/validate.sh             # sin clúster: Kustomize, kubeconform 1.37.1 estricto, Trivy, scripts y compose.yaml
scripts/cluster-down.sh         # borra el clúster y TODOS sus datos
```

Carga y resiliencia (E5), con k6 en la misma laptop y prioridad mínima; cada una toma los candados de turno y del
clúster, exige 6 GB libres y se detiene si quedan menos de 3 GB. Resultados en
[docs/evidencias/k3d-microservicios](docs/evidencias/k3d-microservicios/README.md):

```bash
tests/run-hpa.sh                       # escalado de Core con la JVM caliente: 0→40 usuarios en 1 min, 3 min y bajada en 1 min
tests/resiliencia.sh caidas            # borra un pod de Core, el de Documentos y el de web bajo carga
tests/resiliencia.sh actualizaciones   # rollout restart de Core y de Documentos bajo carga
tests/exportaciones.sh                 # 5 y 10 exportaciones pesadas a la vez, Documentos con 1 y 2 réplicas
```

`scripts/imagenes.sh` construye las tres imágenes desde los worktrees `k3d` del backend y el frontend
(`BACKEND_DIR` / `FRONTEND_DIR` para otros), las etiqueta con el commit corto, comprueba en cada nodo que se
importaron y escribe las etiquetas en `k8s/overlays/local/imagenes/kustomization.yaml`. Exige el repositorio sin
cambios sin confirmar. Si el 8090 está ocupado, `PUERTO=18080`; entonces hay que cambiar también la dirección de
`k8s/overlays/local/core.yaml` (enlaces de los correos y CORS).

El contexto `k3d-propuestas` se añade a `~/.kube/config` (Headlamp lo ve) sin cambiar el activo. Las claves se
generan una vez y viven solo en el clúster. Para leer la de `admin@uce.edu.ec`:

```bash
kubectl --context k3d-propuestas -n propuestas get secret core -o jsonpath='{.data.SEED_ADMIN_PASSWORD}' | base64 -d; echo
```

Para repetir solo la preparación de RustFS (un Job no se modifica; se borra y se aplica de nuevo):

```bash
kubectl --context k3d-propuestas -n propuestas delete job rustfs-init
kubectl --context k3d-propuestas apply -k k8s/overlays/local
```

## Reserva con Docker Compose (sin Kubernetes)

La misma aplicación con Docker Compose: PostgreSQL, RustFS (con su bucket, cuentas, políticas y vencimiento de
1 día, preparados con los mismos archivos de `k8s/base/rustfs-init/`), Core, Documentos, web y Mailpit, en una red
propia. Las claves las genera un contenedor en el volumen `claves`; no dependen de bash ni de openssl del equipo
ni se guardan en git. Los contenedores corren sin root (UID arbitrario con grupo 0, salvo RustFS, que usa el suyo),
con raíz de solo lectura y sin capacidades. Solo se publica en `127.0.0.1`, en puertos que no chocan con k3d:

- Aplicación: http://localhost:18080 (`/api` y `/q` a Core, `/` a la web)
- Mailpit: http://localhost:18025

Usa las imágenes `propuestas/{core,documentos,web}` con la etiqueta del commit de los submódulos; si no existen,
`docker compose up` las construye desde `apps/` (hace falta `git submodule update --init`) o se pueden construir
antes con `scripts/imagenes.sh`. Otra etiqueta: `ETIQUETA_BACKEND=<commit> ETIQUETA_WEB=<commit> docker compose up -d`.

```bash
docker compose up -d --wait     # arranca y espera a que todo esté sano (la primera vez, unos 2 min)
docker compose exec core sh -c '. /etc/propuestas/claves/env; echo "$SEED_ADMIN_PASSWORD"'   # clave de admin@uce.edu.ec
COMPOSE=compose.yaml APP=http://localhost:18080 tests/e2e-export.sh   # exportación de punta a punta
docker compose stop             # detiene sin borrar datos
docker compose down -v          # borra contenedores, red y volúmenes (datos y claves)
```

## Releases

Los submódulos fijan la versión de la aplicación. `scripts/bump-submodules.sh` avanza `apps/*` a la rama de
`.gitmodules` (main por defecto), actualiza las etiquetas por defecto de `compose.yaml` y hace el commit (`-y` no
pregunta). Al publicarlo en `main` (o al crear una etiqueta `v*`), `release.yml` construye Core, Documentos y web
desde el commit de cada submódulo, las escanea con Trivy y las publica en GHCR como
`propuestas-{core,documentos,web}:<commit corto>`. El despliegue es manual; no hay commits del bot.

Decisiones: [docs/decisiones.md](docs/decisiones.md). Operación: [docs/runbook.md](docs/runbook.md).
