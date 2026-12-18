# thesis-deploy

Repositorio de despliegue cloud-native (GitOps) de la plataforma de propuestas
técnico-económicas. Fija las versiones exactas de la app como **submódulos git** y
describe el despliegue con **Kustomize**; **Argo CD** sincroniza el clúster desde este repo.

```
apps/backend, apps/frontend   submódulos (thesis-back-quarkus, thesis-front-react)
clusters/local/               configuración k3d
clusters/aws-floci/           VM aws-lab-1 (Docker + Floci, AWS emulado) y su cloud-init (plan 035)
k8s/argocd/                   values de Argo CD y app-of-apps (root-local/lab/prod)
k8s/platform/                 add-ons por directorio: CloudNativePG, cert-manager+issuers, kube-prometheus-stack, loki, tempo, alloy, dashboards, sealed-secrets
k8s/apps/                     Applications de la app por entorno
k8s/propuestas/{base,overlays/{local,lab,prod,vps,aws}}   manifiestos Kustomize (Documentos solo en overlays/aws)
infra/hetzner/                OpenTofu: Hetzner + k3s (plan 010)
infra/aws-floci/              OpenTofu: EKS + RDS + ECR + S3 + Secrets Manager + ALB sobre AWS emulado (plan 035)
compose.stage03-local.yaml    alternativa local con Docker Compose (Core + Documentos + web, sin k3d)
scripts/                      vps/ (up, down, smoke, restore-drill, hpa-test, screenshots, lab-vm), install-tools, prod-up/down, cluster-local-up/down, build-local-images, stage03-local-up, bootstrap, validate, bump-submodules, seal-jwt, lab/ (tunnel-url), aws-floci/ (up, down, root, lab-vm, local-up, e2e-export, smoke, kubeconfig, add-workers, cluster-prep, copy-images, restore-drill, hpa-test, ca, sync-secrets, screenshots)
tests/                        chaos/, load/, screenshots/, run-all.sh, security-scans.sh (pruebas de resiliencia, carga y seguridad)
.github/workflows/            validate.yml (PR/push), release.yml (build+push GHCR+bump GitOps)
docs/                         decisiones.md, runbook.md, evidencias/ (corridas verificadas; índice en evidencias/README.md)
```

## Requisitos
podman rootless (con `podman.socket`), `gh`, y la delegación de cgroups `cpuset`
(ver [docs/decisiones.md](docs/decisiones.md)). Las CLIs se instalan con `scripts/install-tools.sh`.

## Microservicios en k3d (en curso)

Manifiestos nuevos en `k8s/base` y `k8s/overlays/local`: Core (2 a 6 réplicas en la base; 2 a 4 en la laptop), Documentos y web, con PostgreSQL,
RustFS, Prometheus y Mailpit, en un clúster k3d. Aplicación en http://propuestas.localhost:8090 (`/api` va a Core y
`/` a la web; Documentos, RustFS, `/q` y las métricas no se publican). Requiere Docker, k3d, kubectl, jq, openssl,
git y curl, y unos 3 GB de memoria libre.

```bash
scripts/local-up.sh             # todo con un comando: clúster, imágenes, claves, plataforma y aplicación; se puede repetir
tests/aplicacion.sh             # pods, migraciones, rutas del ingress, inicio de sesión, red y Prometheus
tests/plataforma.sh             # permisos, red, datos y métricas de la plataforma; reinicia PostgreSQL y RustFS
scripts/validate.sh             # sin clúster: Kustomize, kubeconform 1.37.1 estricto, Trivy y sintaxis de los scripts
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
`k8s/overlays/local/core.yaml` (enlaces de los correos y CORS). Los manifiestos antiguos se revisan con
`scripts/validate-antiguo.sh` hasta que se retiren.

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

## Levantar local en 3 comandos
```bash
scripts/cluster-local-up.sh
scripts/build-local-images.sh      # BACKEND_DIR / FRONTEND_DIR para apuntar a otros worktrees
scripts/bootstrap.sh local
```
App en http://propuestas.127.0.0.1.sslip.io:8080

## Alternativa local con Docker Compose (sin k3d)

Si `k3d` no está instalado, `scripts/stage03-local-up.sh` levanta Core, Documentos, nginx,
PostgreSQL, Floci 2.4.0 y Mailpit con `compose.stage03-local.yaml`, construyendo las imágenes
desde los repositorios hermanos (`BACKEND_DIR` / `FRONTEND_DIR` apuntan a otros worktrees).
Aplicación en http://127.0.0.1:8080/. Todo escucha solo en loopback y los pares RSA se generan
en `.local-stage03/` (ignorado por Git). **Es solo local:** no prueba Kubernetes, TLS interno,
permisos IAM diferenciados ni AWS real, y no sustituye los manifiestos GitOps. Detener sin borrar
datos: `LOCAL_STAGE03_GID="$(id -g)" docker compose -f compose.stage03-local.yaml stop`.
Verificaciones: [cronograma local (etapa 04)](docs/evidencias/stage04-cronograma-local-2026-11.md)
y, con Kubernetes, [Floci local con microservicios](docs/evidencias/floci-local-microservicios-2026-11.md).

## Producción (Hetzner + k3s con OpenTofu)
```bash
export HCLOUD_TOKEN=... TF_VAR_admin_cidrs='["<tu-ip>/32"]'
scripts/prod-up.sh      # crea red, firewall, 2 VMs, k3s y Argo CD
scripts/prod-down.sh    # destruye todo
```
Detalles, costos y state: [infra/hetzner/README.md](infra/hetzner/README.md).

## Nube emulada (AWS con Floci, plan 035)
Sustituto ejecutable de producción: OpenTofu crea EKS, RDS (PostgreSQL 18), ECR, S3, Secrets Manager, KMS, ALB, ACM y Route 53
en un emulador AWS (Floci) que corre en la VM `aws-lab-1` del laboratorio. App en `http://<IP de aws-lab-1>:8080` (ALB emulado). Floci 2.4.0 termina TLS en el listener `:8443` (verificado con la CA del ACM en [la evidencia local](docs/evidencias/floci-local-microservicios-2026-11.md)); Floci 2.3.0, usado en las corridas v1/v2, no lo hacía (ver límites en la evidencia v2). Manual de despliegue verificado: `manual-despliegue-floci/` (repo de documentación).
Se construyen **tres imágenes** (`propuestas-api`, `propuestas-web`, `propuestas-documentos`) y el overlay `aws` despliega Core, Documentos y web como Deployments separados.
**Modo local** (Floci en el propio equipo, sin VM ni SSH, un nodo): `scripts/aws-floci/local-up.sh --revision <rama>` construye las imágenes, las copia a ECR con skopeo y ejecuta `up.sh`; `scripts/aws-floci/e2e-export.sh` prueba la exportación POST + ticket de los 8 documentos.
`scripts/aws-floci/up.sh` · detalles: [clusters/aws-floci/README.md](clusters/aws-floci/README.md), runbook y
[docs/evidencias/aws-floci-2026-10.md](docs/evidencias/aws-floci-2026-10.md) (v1) y [aws-floci-2026-10-v2.md](docs/evidencias/aws-floci-2026-10-v2.md) (plan 040, sin brechas) y [verificacion-manuales-2026-10.md](docs/evidencias/verificacion-manuales-2026-10.md) (verificación en frío de los manuales, plan 042).

## Despliegue en un VPS genérico (plan 041)
Una máquina Ubuntu 24.04 con IP pública y SSH (4 vCPU / 8 GB): `scripts/vps/up.sh <ip> --domain <dominio> --issuer <letsencrypt-prod|letsencrypt-staging|selfsigned-ca> [--email <correo>] [--agent <ip2>]`
instala k3s, Argo CD y toda la plataforma (TLS, PostgreSQL con respaldos a S3, observabilidad, HPA). `scripts/vps/down.sh <ip> --yes` lo desmonta.
Manual verificado: `manual-despliegue-vps/` (repo de documentación). Detalles: [docs/evidencias/vps-2026-10.md](docs/evidencias/vps-2026-10.md), [verificación en frío del manual](docs/evidencias/verificacion-manuales-2026-10.md), runbook y decisiones.

## Releases
Los submódulos fijan la versión de la app. **Cómo hacer un release:**
`scripts/bump-submodules.sh` (avanza `apps/*` a `main`, pide confirmación, commitea; `-y` no interactivo) y `git push`.
`release.yml` construye cada imagen desde el SHA del submódulo, la escanea (Trivy), la publica en GHCR como
`propuestas-{api,web}:<sha7>` y el bot commitea los tags en `k8s/propuestas/overlays/prod` (`[skip ci]`); Argo CD sincroniza.
**Límite:** `release.yml` construye solo `api` y `web`; no hay imagen `propuestas-documentos` en GHCR y los manifiestos de `k8s/propuestas/base` no incluyen Documentos. Documentos se despliega únicamente con `overlays/aws` (imagen construida y copiada a ECR por `scripts/aws-floci/local-up.sh`); `local`, `lab`, `prod` y `vps` siguen sin él.
Validar manifiestos: `scripts/validate.sh`.

Decisiones y pilares: [docs/decisiones.md](docs/decisiones.md). Operación: [docs/runbook.md](docs/runbook.md).
