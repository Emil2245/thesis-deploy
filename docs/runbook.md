# Runbook

Operación local del clúster k3d `propuestas`. Todo con el contexto `k3d-propuestas`; nunca con el activo de
`~/.kube/config`.

```bash
export PATH=$HOME/.local/bin:$PATH
K="kubectl --context k3d-propuestas -n propuestas"
```

## Operación

| Qué | Cómo |
|---|---|
| Levantar o repetir | `scripts/local-up.sh` |
| Cargar los datos o repetir la carga | `scripts/datos.sh k3d [cuentas\|catalogo\|ejemplos]` |
| Estado | `$K get pods,hpa,pdb -o wide` |
| Registros | `$K logs deploy/core --tail=100 -f` (también `deploy/documentos`, `deploy/web`, `statefulset/postgres`) |
| Base de datos | `$K exec -it postgres-0 -- psql -U propuestas propuestas` |
| Prometheus | `$K port-forward svc/prometheus 29090:9090` y abrir http://localhost:29090/targets |
| Mailpit | `$K port-forward svc/mailpit 28025:8025` y abrir http://localhost:28025 |
| Nueva versión | Commit en el backend o el frontend, avanzar el submódulo y `scripts/local-up.sh`. La etiqueta de la imagen es el commit corto |
| Otra copia del código | `BACKEND_DIR=/ruta FRONTEND_DIR=/ruta scripts/local-up.sh`. Exige el repositorio sin cambios sin confirmar |
| Volver atrás | `git revert` del commit que cambió `k8s/overlays/local/imagenes/kustomization.yaml` y `$K apply -k k8s/overlays/local` |
| Repetir la preparación de RustFS | `$K delete job rustfs-init` y `kubectl --context k3d-propuestas apply -k k8s/overlays/local` |
| Claves | `scripts/secretos.sh` las crea una vez; para regenerarlas, las órdenes que imprime |
| Apagar | `k3d cluster stop propuestas` |
| Borrar todo | `scripts/cluster-down.sh` (base, archivos y claves) |

### OpenShift Developer Sandbox

Con `oc` en sesión y el proyecto `<usuario>-dev` activo; las órdenes son las mismas cambiando `$K` por `oc`.

| Qué | Cómo |
|---|---|
| Levantar, repetir o encender tras el apagado de 12 h | `scripts/openshift-up.sh` |
| Nueva versión | `scripts/bump-submodules.sh` cambia también `newTag` en `k8s/overlays/openshift/kustomization.yaml`. Publicarlo en `main`, esperar a que `release.yml` suba las imágenes a GHCR y `scripts/openshift-up.sh` |
| Otro Sandbox u otro usuario | `oc login` con el nuevo y `scripts/openshift-up.sh`: reescribe `parametros.env` con su host |
| Prueba de punta a punta | `APP=https://<host> CONTEXTO="$(oc config current-context)" NAMESPACE="$(oc project -q)" tests/e2e-export.sh` |
| Borrar todo | `oc delete -k k8s/overlays/openshift` y `oc delete secret,pvc -l app.kubernetes.io/part-of=propuestas` |

Las pruebas de carga E5 (`tests/run-hpa.sh`, `tests/resiliencia.sh caidas|actualizaciones`,
`tests/exportaciones.sh`) apuntan por omisión a k3d. Contra OpenShift, con las tres variables
(y sin ningún clúster k3d corriendo en la laptop, para no falsear la latencia):

```bash
export CONTEXTO="$(oc config current-context)" NAMESPACE="$(oc project -q)" \
  APP=https://propuestas-<usuario>-dev.apps.<dominio>
CUENTAS_PRUEBA=si scripts/openshift-up.sh && tests/run-hpa.sh docs/evidencias/openshift-e5/escalado
```

Mira `oc describe quota compute-deploy` antes de subir Documentos a 2 réplicas. Resultados en
`docs/evidencias/openshift-e5/README.md`. Los demás `tests/*.sh` usan el contexto de k3d.

## Problemas frecuentes

**«La base se creó con otras migraciones» o Core no arranca con `Migrations have failed validation`.** La base es de una
versión anterior a la de Core. Hay que recrearla: [README](../README.md#recrear-una-base-de-una-versión-anterior).

**El administrador recibe 403 `clave-publica`.** Su clave es una de las públicas de prueba. Con `SEED_ADMIN_PASSWORD` en el
Secret `core`, basta reiniciar Core: `$K rollout restart deploy/core`.

**Una ruta de la web abierta directamente da 301 al puerto 8080 o 403** (por ejemplo `/plantillas`, que
coincide con la carpeta estática `plantillas/`). Corregido en el `nginx/default.conf` de `thesis-front-react`
(`2dab02c`); pasa con una imagen web anterior a ese commit: actualice el submódulo y la etiqueta.

**Inicio de sesión con 429 `demasiados-intentos`.** Cinco claves erróneas en 15 minutos bloquean ese correo
15 minutos (plan 045 del backend; `AUTH_LOGIN_MAX_FALLOS`, `AUTH_LOGIN_VENTANA`, `AUTH_LOGIN_BLOQUEO`). Para
desbloquear antes: `$K exec postgres-0 -- psql -U propuestas propuestas -c "DELETE FROM intento_inicio_sesion
WHERE email = 'correo@ejemplo'"`.

**El puerto 8090 está ocupado.** `cluster-up.sh` lo detecta y se detiene. Use otro libre, por ejemplo
`PUERTO=18090 scripts/local-up.sh`; el 18080 lo usa la reserva Compose. Cambie también la dirección en
`k8s/overlays/local/core.yaml` (`APP_FRONTEND_BASE_URL` y `CORS_ORIGINS`): si no, el navegador rechaza la API
por CORS y los enlaces de los correos apuntan al 8090. Las pruebas leen `PUERTO`.

**El clúster se creó con otro puerto.** El puerto se fija al crear el clúster. `cluster-up.sh` avisa y se
detiene. Hay que recrearlo: `scripts/cluster-down.sh -y` y luego `PUERTO=... scripts/local-up.sh`. Se pierden los
datos.

**Reinicios tras apagar la laptop.** Al volver, los pods arrancan de nuevo y su contador de reinicios sube. No es
un fallo: `tests/aplicacion.sh` descuenta los reinicios que coinciden con el arranque del nodo. Si el clúster no
volvió solo, `scripts/local-up.sh`. Si Core no está listo, espere a PostgreSQL: con una sola base, Core no está
listo mientras ella arranca.

**El HPA escala solo, sin carga.** Una JVM recién desplegada gasta mucha CPU compilando (JIT). Con pocas
peticiones puede pasar el 60 % y el HPA sube a 3 o 4 réplicas; baja a 2 unos 2 minutos después. Para medir el
escalado, caliente antes: `tests/run-hpa.sh` lo hace durante 90 s. Las pruebas cuentan solo las réplicas listas.

**Una imagen propia no llega a un nodo (H14).** Con Docker 29, `k3d image import` informa éxito y no importa una
imagen descargada de un registro. Por eso solo se importan las tres propias, construidas en el equipo, y
`scripts/imagenes.sh` comprueba cada nodo con `crictl`. Si un pod queda en `ErrImagePull` con una imagen
`propuestas/*`, repita `scripts/imagenes.sh`. Las imágenes de terceros las descarga cada nodo.

**Falta memoria.** El clúster usa unos 2,5 GB en reposo; construir el backend pide bastante más. `local-up.sh`
se detiene con menos de 3 GB libres y avisa con menos de 6. Las pruebas de carga exigen 6 GB y se detienen si
quedan menos de 3. Core y Documentos tienen 768 MiB de límite y el heap al 50 %: el resto es para la memoria
nativa. Documentos genera 2 archivos a la vez por réplica; los demás esperan hasta 15 s y luego reciben 503. Si
un pod sale `OOMKilled` en `$K get pods`, revise que no se haya cambiado el heap ni ese límite.

**Exportar da 503.** Documentos o RustFS no están disponibles, o la cola de Documentos está llena. Core sigue
funcionando. Mire `$K get pods` y los registros de `deploy/documentos`.

## Imágenes base

Las bases van fijadas por digest en cada Dockerfile (backend y frontend). La imagen final aplica además las
correcciones del sistema (`microdnf update` en UBI, `apk upgrade` en Alpine). Docker guarda esa capa en caché:
para traer correcciones nuevas, actualice la etiqueta y el digest de la base, o construya con `--no-cache`.

## Integración continua

- `validate.yml`: `scripts/validate.sh` en cada PR y en `main`.
- `release.yml`: construye las tres imágenes desde el commit de cada submódulo, falla si Trivy encuentra un
  CRITICAL con corrección y las publica en GHCR como `propuestas-{core,documentos,web}:<commit corto>`. Solo
  desde `main` o etiquetas `v*`.
- `scripts/bump-submodules.sh` avanza los submódulos, actualiza las etiquetas de `compose.yaml` y hace el commit.
