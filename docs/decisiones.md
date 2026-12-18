# Decisiones

Versión breve tras el recorte del 2026-12-18; se reescribe en E7. El detalle y los motivos están en
`thesis-docs/plan/architecture/10-recorte-y-microservicios-k3d-openshift.md` y
`11-plan-por-etapas-k3d.md`.

| Tema | Decisión | Dónde |
|---|---|---|
| Contenedores | Imágenes OCI de Core, Documentos y web; publicadas en GHCR por `release.yml` | `apps/*`, `.github/workflows/release.yml` |
| Orquestación | Kubernetes: **k3d** (k3s 1.37.1) en la laptop; OpenShift Developer Sandbox como nube | `scripts/cluster-up.sh`, `k8s/` |
| Manifiestos | **Kustomize**: `k8s/base` y overlays (`local`; `openshift` pendiente) | `k8s/` |
| Escalado | Core: HPA por CPU (2–6 en la base, 2–4 en la laptop) y PDB; Documentos y web, 1 réplica | `k8s/base/core.yaml` |
| Base de datos | PostgreSQL 18 de sclorg (digest fijo), StatefulSet de una réplica | `k8s/base/postgres.yaml` |
| Archivos exportados | **RustFS** 1.0.7, bucket privado; Documentos escribe y lee, Core solo lee; vencimiento de 1 día en `exports/` | `k8s/base/rustfs*.yaml` |
| Monitoreo | Un Prometheus sin operador; Core por Service *headless* (cada réplica) y Documentos | `k8s/base/prometheus*` |
| Seguridad | Sin root (UID arbitrario en el overlay local), raíz de solo lectura, sin capacidades, seccomp, NetworkPolicy, Trivy | `k8s/base`, `scripts/validate.sh` |
| Secretos | Generados por `scripts/secretos.sh`; viven solo en el clúster | `scripts/secretos.sh` |
| Integración continua | `validate.yml` y `release.yml`; despliegue manual reproducible (sin GitOps) | `.github/workflows/` |
| Reserva | Docker Compose con la misma aplicación; claves generadas en un contenedor | `compose.yaml`, `compose/` |

**Retirado el 2026-12-18 (E6):** los entornos Hetzner, AWS emulado con Floci, VPS y laboratorio Hyper-V, con su
OpenTofu, Argo CD, la plataforma de observabilidad y operadores (Grafana, Loki, Tempo, Alloy, cert-manager,
CloudNativePG, Sealed Secrets) y los manifiestos `k8s/propuestas`. Siguen en la historia de git (etiqueta
`pre-recorte-2026-12-17`) y sus mediciones en `docs/evidencias/`, que la tesis cita.
