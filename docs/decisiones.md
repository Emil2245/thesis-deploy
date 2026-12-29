# Decisiones

Decisiones vigentes del despliegue. Los motivos completos están en `thesis-docs/plan/architecture/`, documentos
10 y 11.

| Tema | Decisión |
|---|---|
| Clúster local | **k3d** 5.9.0 con k3s 1.37.1: un servidor y dos agentes. Trae ingress (Traefik) y métricas para el HPA. Aplicación en `http://propuestas.localhost:8090` |
| Servicios | **Core** (API, cálculo y datos) y **Documentos** (genera los archivos), más la web. Core escala por CPU con HPA y PDB: de 2 a 6 réplicas en la base, de 2 a 4 en la laptop. Documentos y web, 1 réplica |
| Manifiestos | Kustomize: `k8s/base` sin usuario fijo ni namespace, y los overlays `k8s/overlays/local` (k3d) y `k8s/overlays/openshift` (Sandbox). Mailpit es un componente común (`k8s/components/mailpit`) |
| Nube | **OpenShift Developer Sandbox** (proyecto `emil2245-dev`), desplegado el 2026-12-19 con `scripts/openshift-up.sh`: imágenes de GHCR, tres Routes con TLS *edge* sobre un host (`/`, `/api`, `/q`), Core de 2 a 4 réplicas por la cuota de 3 CPU solicitadas y límite de 2 CPU en Core. Despliegue manual, sin GitOps |
| Archivos | **RustFS** 1.0.7, bucket privado. Documentos escribe y lee; Core solo lee. Vencimiento de 1 día en `exports/` |
| Descarga | Core entrega un **ticket** de un solo uso, válido 5 minutos. El navegador lo canjea y Core transmite el archivo desde RustFS. RustFS no se publica |
| Base de datos | PostgreSQL 18 de sclorg, StatefulSet de una réplica con volumen |
| Datos | Flyway solo crea el esquema. `scripts/datos.sh` carga cuentas, catálogo y ejemplos con los scripts del backend, igual en k3d, OpenShift y Compose. Ningún script borra una base |
| Monitoreo | **Solo Prometheus**, sin operador. Ve cada réplica de Core por un Service *headless* y a Documentos |
| Red | **NetworkPolicy**: todo denegado salvo los caminos necesarios. Documentos, RustFS, `/q` y las métricas no salen por el ingress |
| Usuario | La base no fija usuario. El overlay asigna un **UID arbitrario** (`1000730000`, grupo 0) a todos los pods, como OpenShift. Raíz de solo lectura, sin capacidades y seccomp |
| Imágenes | Propias: construidas en la laptop con la etiqueta del commit e importadas en cada nodo con comprobación (H14). Bases y terceras fijadas por digest |
| Memoria | Core y Documentos con 768 MiB de límite y heap al 50 %. Documentos genera 2 archivos a la vez por réplica |
| Secretos | Los genera `scripts/secretos.sh` y viven solo en el clúster |
| Correo | Mailpit en k3d y en OpenShift: el Sandbox no tiene SMTP, así que los correos de registro e invitación se leen con `oc port-forward svc/mailpit`. Un SMTP real queda pendiente |
| Reserva | **Docker Compose** con la misma aplicación en `127.0.0.1:18080`. Claves generadas en un contenedor; red propia |
| Integración continua | `validate.yml` y `release.yml` (tres imágenes a GHCR). Despliegue manual |

**Retirado:** los entornos Hetzner, AWS emulado con Floci, VPS y laboratorio Hyper-V; OpenTofu, Argo CD,
Grafana, Loki, Tempo, Alloy, OpenTelemetry, cert-manager, CloudNativePG, Sealed Secrets y los manifiestos
`k8s/propuestas`. Siguen en la historia de git (etiqueta `pre-recorte-2026-12-17`). Sus mediciones quedan en
`docs/evidencias/`, que la tesis cita.
