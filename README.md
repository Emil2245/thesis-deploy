# thesis-deploy

Despliegue local de la plataforma de propuestas técnico-económicas. Son tres microservicios:

- **Core**: API REST, cálculo y datos.
- **Documentos**: genera los archivos XLSX, PDF, DOCX y MSPDI.
- **web**: la interfaz.

Corren en Kubernetes con **k3d**, junto a PostgreSQL, RustFS (almacén S3 privado), Prometheus y Mailpit, y en la
nube en el **OpenShift Developer Sandbox** con las mismas piezas ([más abajo](#openshift-developer-sandbox)). Hay
también una reserva con **Docker Compose**, sin Kubernetes.

El código de la aplicación entra como submódulos: `apps/backend` (thesis-back-quarkus) y `apps/frontend`
(thesis-front-react). Cada submódulo fija un commit.

## Requisitos

Linux x86-64 con unos 6 GB de memoria libre para construir las imágenes. En reposo el clúster usa unos 2,5 GB.

| Herramienta | Versión probada | Uso |
|---|---|---|
| Docker Engine con Compose | 29.10 (Compose 5.8) | obligatorio |
| k3d | 5.9.0 | obligatorio |
| kubectl | 1.35 | obligatorio |
| jq, openssl, git, curl | jq 1.8, OpenSSL 4.0, git 2.56, curl 8.21 | obligatorios |
| k6 | 2.4.0 | opcional: pruebas de carga |
| kubeconform | 0.8.0 | opcional: `scripts/validate.sh` |
| Trivy | 0.77.0 | opcional: `scripts/validate.sh` y `tests/security-scans.sh` |
| shellcheck | — | opcional: `scripts/validate.sh` lo omite si no está |

Los scripts buscan también las herramientas en `~/.local/bin`. Hace falta internet la primera vez: se
descargan las imágenes base y las de terceros.

## Levantar todo

```bash
git clone --recurse-submodules https://github.com/Emil2245/thesis-deploy.git
cd thesis-deploy
scripts/local-up.sh
```

k3d sugiere `kubectl config use-context k3d-propuestas`: no hace falta. Los scripts no cambian el contexto activo y
todos los comandos de esta guía usan `--context k3d-propuestas`.

`local-up.sh` crea el clúster, construye las tres imágenes, genera las claves, aplica los manifiestos y espera a
que la aplicación responda. Se puede repetir sin perder datos. La primera vez tarda unos 10 minutos, casi todo en
construir el backend. Si se clonó sin `--recurse-submodules`, el script inicializa los submódulos.

Aplicación: **http://propuestas.localhost:8090**. No hace falta tocar `/etc/hosts`: `*.localhost` apunta al
propio equipo.

Cuentas sembradas: `admin@uce.edu.ec`, `john@uce.edu.ec` y `ana@gmail.com`. Las claves se generan al crear el
clúster y no están en git. Clave del administrador:

```bash
kubectl --context k3d-propuestas -n propuestas get secret core -o jsonpath='{.data.SEED_ADMIN_PASSWORD}' | base64 -d; echo
```

Al final, `scripts/ejemplos.sh` carga en la cuenta del administrador los tres proyectos de ejemplo que cualquier
usuario puede copiar. Repetirlo no duplica ni cambia nada. Con `EJEMPLOS=no` no se cargan. Compose no los carga solo:
use `apps/backend/scripts/cargar-ejemplos.sh`, que explica cómo.

Los scripts usan siempre `--context k3d-propuestas`. El contexto se añade a `~/.kube/config` sin cambiar el
activo.

## Herramientas de observación

- **Headlamp**: abrirlo y elegir el contexto `k3d-propuestas`; lee `~/.kube/config`.
- **Prometheus**: `kubectl --context k3d-propuestas -n propuestas port-forward svc/prometheus 29090:9090` y abrir
  http://localhost:29090/targets. Core (cada réplica) y Documentos deben estar en UP.
- **Mailpit** (correos de registro e invitación): `kubectl --context k3d-propuestas -n propuestas port-forward
  svc/mailpit 28025:8025` y abrir http://localhost:28025.

Si esos puertos están ocupados, use otros libres.

## Apagar y borrar

```bash
k3d cluster stop propuestas      # apaga sin borrar datos; scripts/local-up.sh lo vuelve a encender
scripts/cluster-down.sh          # borra el clúster con la base, los archivos y las claves (-y no pregunta)
```

## OpenShift Developer Sandbox

La misma aplicación en la nube, con las imágenes publicadas en GHCR (`release.yml`). Solo hace falta `oc`, `jq`,
`openssl` y `curl`; no se construye nada en la laptop.

```bash
oc login --token=... --server=https://api....openshiftapps.com:6443   # «Copy login command» en la consola
scripts/openshift-up.sh
```

El script usa el proyecto activo de `oc` (`<usuario>-dev`), deduce el host público de la consola y lo escribe en
`k8s/overlays/openshift/parametros.env`, genera las claves en el proyecto si no existen y aplica
`k8s/overlays/openshift`. Se puede repetir sin perder datos. Tarda unos 2 minutos.

Aplicación: **https://propuestas-emil2245-dev.apps.rm1.0a51.p1.openshiftapps.com** (Sandbox de `emil2245`).

```bash
oc get secret core -o jsonpath='{.data.SEED_ADMIN_PASSWORD}' | base64 -d; echo   # clave de admin
oc port-forward svc/prometheus 29090:9090     # http://localhost:29090/targets
oc port-forward svc/mailpit 28025:8025        # http://localhost:28025: correos de registro e invitación
APP=https://<host> CONTEXTO="$(oc config current-context)" NAMESPACE="$(oc project -q)" tests/e2e-export.sh
```

Diferencias con k3d: Routes con TLS en el router en lugar del Ingress, UID que asigna OpenShift, DNS en
`openshift-dns`, Core de 2 a 4 réplicas por la cuota de 3 CPU solicitadas, y sin SMTP real (los correos quedan en
Mailpit). El Sandbox apaga los pods a las 12 horas y caduca a los 30 días: `scripts/openshift-up.sh` los vuelve a
encender. Para borrarlo todo: `oc delete -k k8s/overlays/openshift` y `oc delete secret,pvc -l
app.kubernetes.io/part-of=propuestas`.

## Reserva con Docker Compose

La misma aplicación sin Kubernetes, en http://localhost:18080 (Mailpit en http://localhost:18025). Usa las
imágenes `propuestas/*` con la etiqueta del commit de los submódulos; si no existen, las construye desde `apps/`.

```bash
docker compose up -d --wait
docker compose exec core sh -c '. /etc/propuestas/claves/env; echo "$SEED_ADMIN_PASSWORD"'   # clave de admin
docker compose down -v           # borra contenedores, red, datos y claves
```

## Pruebas y validación

Con el clúster encendido:

```bash
tests/aplicacion.sh              # pods, migraciones, ingress, inicio de sesión, red y Prometheus
tests/plataforma.sh              # permisos, red, datos y métricas; reinicia PostgreSQL y RustFS
tests/e2e-export.sh              # 8 exportaciones con ticket de un solo uso
tests/fallos-parciales.sh        # Documentos o RustFS caídos: Core sigue y responde 503
tests/security-scans.sh          # Trivy (falla con CRITICAL) y Pod Security «restricted»
COMPOSE=compose.yaml APP=http://localhost:18080 tests/e2e-export.sh   # lo mismo contra Compose
```

Sin clúster: `scripts/validate.sh` (Kustomize, kubeconform estricto, Trivy de configuración, scripts y
`compose.yaml`).

Carga y resiliencia con k6 (exigen 6 GB libres): `tests/run-hpa.sh`, `tests/resiliencia.sh caidas`,
`tests/resiliencia.sh actualizaciones` y `tests/exportaciones.sh`. La colección Bruno del backend:
`tests/bruno.sh` (necesita `bru`).

Evidencias (OpenShift: [docs/evidencias/openshift-e5](docs/evidencias/openshift-e5/README.md)): [docs/evidencias/k3d-microservicios](docs/evidencias/k3d-microservicios/README.md). Las carpetas
de otros entornos en `docs/evidencias/` son históricas.

## Estructura

```
apps/backend, apps/frontend   submódulos
k8s/base/                     Core, Documentos, web, PostgreSQL, RustFS, Prometheus, ingress y NetworkPolicy
k8s/overlays/local/           k3d: etiquetas de las imágenes, Mailpit, UID arbitrario, Core de 2 a 4 réplicas
k8s/overlays/openshift/       OpenShift Developer Sandbox: Routes con TLS edge, parametros.env, NetworkPolicy y Core
k8s/components/mailpit/       Mailpit, componente común de los dos overlays
compose.yaml, compose/        reserva con Docker Compose
scripts/                      local-up, openshift-up, cluster-up, cluster-down, imagenes, secretos, plataforma-up, validate, bump-submodules
tests/                        pruebas del clúster, de Compose y de carga (load/, con k6)
.github/workflows/            validate.yml y release.yml (imágenes a GHCR)
```

Más: [docs/runbook.md](docs/runbook.md) (operación y problemas) y [docs/decisiones.md](docs/decisiones.md).
