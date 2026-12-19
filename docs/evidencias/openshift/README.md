# Evidencias — OpenShift Developer Sandbox (2026-12-19)

Despliegue en el proyecto `emil2245-dev` (clúster `rm1`) con `scripts/openshift-up.sh` e imágenes de
GHCR: `propuestas-core` y `propuestas-documentos` `f519cfb`, `propuestas-web` `2976fe8`.
Aplicación: https://propuestas-emil2245-dev.apps.rm1.0a51.p1.openshiftapps.com

| Archivo | Qué muestra |
|---|---|
| `01-login-bloqueado.png` | Inicio de sesión tras 6 intentos fallidos: «Demasiados intentos fallidos. Espere 15 minutos…» (plan 045 del backend) |
| `02-docx-motivo.png` | Exportar DOCX sin especificaciones técnicas: el aviso muestra el motivo que manda el backend |
| `03-consola-pods.png` | Consola de OpenShift: pods en `Running`, `rustfs-init` en `Completed`, 0 reinicios |
| `04-consola-deployments.png` | Deployments `core` (réplicas del HPA), `documentos`, `mailpit`, `prometheus`, `rustfs`, `web` |
| `05-consola-routes.png` | Routes `web` (`/`), `core-api` (`/api`) y `core-q` (`/q`) |
| `06-consola-topologia.png` | Topología en lista de la aplicación `propuestas` |
| `07-consola-hpa.png` | HPA de Core (2 a 4 réplicas) |
| `08-consola-proyecto.png` | Proyecto activo y cuotas del Sandbox, ninguna al límite |
| `09-terminal.png`, `09-terminal.txt` | `oc get pods,hpa,route`, imágenes desplegadas, el bloqueo 401×5 → 429 y `tests/e2e-export.sh` con 0 fallos |

**Cómo se tomaron.** Con el navegador de Orca (CLI `orca`). La pantalla del equipo estaba bloqueada, así que
`orca screenshot` no podía dibujar; cada página se guardó con `orca pdf` y se convirtió a PNG con `pdftoppm`.
El navegador de Orca no tenía sesión de Red Hat, así que la consola es la misma consola web de OpenShift
4.22 (`quay.io/openshift/origin-console:4.22`, marca OKD) ejecutada en `127.0.0.1` y conectada al Sandbox con
el token de `oc`. Por eso las gráficas de uso salen sin datos: esa consola local no llega al monitoreo del
clúster. `01` y `02` se tomaron contra imágenes de las ramas antes de unir a `main`; el resto, sobre las
imágenes finales.
