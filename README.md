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
construir el backend. Si se clonó sin `--recurse-submodules`, el script inicializa los submódulos. Al final carga los
[datos](#datos-y-cuentas).

Aplicación: **http://propuestas.localhost:8090**. No hace falta tocar `/etc/hosts`: `*.localhost` apunta al
propio equipo.

Entre como `admin@uce.edu.ec`. Su clave se genera al crear el clúster y no está en git:

```bash
kubectl --context k3d-propuestas -n propuestas get secret core -o jsonpath='{.data.SEED_ADMIN_PASSWORD}' | base64 -d; echo
```

Los scripts usan siempre `--context k3d-propuestas`. El contexto se añade a `~/.kube/config` sin cambiar el
activo.

## Datos y cuentas

Core solo crea las tablas. Los datos los carga `scripts/datos.sh`, con los scripts de `apps/backend`. `local-up.sh` y
`openshift-up.sh` lo llaman al final; con Compose se ejecuta a mano.

| Paso | Qué carga | Si falla |
|---|---|---|
| `cuentas` | `admin@uce.edu.ec`, `john@uce.edu.ec` y `ana@gmail.com` | se detiene con error |
| `catalogo` | 3 bases centrales de insumos y 694 plantillas de APU | se detiene con error |
| `ejemplos` | 3 proyectos que cualquier usuario puede copiar | solo avisa |

```bash
scripts/datos.sh k3d                  # todo; también openshift o compose
scripts/datos.sh k3d catalogo         # solo un paso
CUENTAS_PRUEBA=no EJEMPLOS=no scripts/local-up.sh   # sin John, Ana ni ejemplos
```

Repetirlo no duplica nada ni cambia lo que ya está. Si usa una opción, repítala en cada despliegue: sin ella, se carga lo
que falte.

**John y Ana tienen una clave pública**, la de `docs/04-SEED-ESCENARIOS.md` del backend. En k3d y Compose se crean; en
OpenShift, que está en internet, no: hay que pedirlas con `CUENTAS_PRUEBA=si`. Si ya existían de un despliegue anterior, no
se quitan y cualquiera puede entrar con ellas: cambie sus claves o desactívelas en la administración de usuarios. Las usan
las pruebas de carga, `tests/fallos-parciales.sh` y `tests/bruno.sh`; si cambió la clave, indique `CLAVE_PRUEBA`.

La clave del administrador que muestran los scripts solo vale si no la cambió ni regeneró los Secrets después de crear la
cuenta. Si no entra, use «olvidé mi contraseña»: el correo llega a Mailpit.

Si el administrador cambió de correo, indique el nuevo con `CUENTA_ADMIN`. Para probar otra copia del backend:
`BACKEND_DIR=/ruta`, la misma en todas las órdenes.

### Recrear una base de una versión anterior

Las bases creadas antes de este cambio no sirven: Core no arranca con ellas. Los scripts lo detectan, se detienen, no
borran nada y, si pudieron comprobar la versión, muestran estas órdenes. Para verlo sin desplegar:
`scripts/datos.sh k3d revisar`.

**Borran todos los datos**, después de guardar una copia. Si una falla, las siguientes no se ejecutan:

```bash
k() { kubectl --context k3d-propuestas -n propuestas "$@"; }     # en OpenShift: oc --context … -n … "$@"
k exec -i statefulset/postgres -- pg_dump -U propuestas propuestas > copia.sql &&
k scale deployment/core --replicas=0 &&
k exec -i statefulset/postgres -- psql -U postgres -c 'DROP DATABASE propuestas WITH (FORCE)' -c 'CREATE DATABASE propuestas OWNER propuestas' &&
scripts/local-up.sh                                              # en OpenShift: scripts/openshift-up.sh
```

Las claves guardadas siguen sirviendo. Con Compose basta `docker compose down -v` y volver a empezar.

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
scripts/datos.sh compose         # cuentas, catálogo y ejemplos; se puede repetir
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
`compose.yaml`) y `tests/bump-submodules.sh` (el script de los submódulos, con repositorios de juguete).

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
scripts/                      local-up, openshift-up, datos, cluster-up, cluster-down, imagenes, secretos, plataforma-up, validate, bump-submodules
tests/                        pruebas del clúster, de Compose y de carga (load/, con k6)
.github/workflows/            validate.yml y release.yml (imágenes a GHCR)
```

Más: [docs/runbook.md](docs/runbook.md) (operación y problemas) y [docs/decisiones.md](docs/decisiones.md).
