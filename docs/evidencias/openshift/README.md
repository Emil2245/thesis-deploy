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
| `06-consola-topologia.png` | Topología de la aplicación `propuestas` (grafo) |
| `07-consola-hpa.png` | HPA de Core (2 a 4 réplicas) |
| `08-consola-proyecto.png` | Cuota `compute-deploy` del Sandbox: CPU y memoria usadas, lejos del límite |
| `10-prometheus-objetivos.png` | Prometheus de la aplicación: Core (2 réplicas) y Documentos en UP |
| `11-prometheus-peticiones.png` | Peticiones por segundo por servicio, últimas 3 h |
| `12-prometheus-memoria.png` | Memoria de heap de la JVM por servicio, últimas 3 h |
| `09-terminal.png`, `09-terminal.txt` | `oc get pods,hpa,route`, imágenes desplegadas, el bloqueo 401×5 → 429 y `tests/e2e-export.sh` con 0 fallos |

**Cómo se tomaron.** El navegador de Orca (CLI `orca`) se usó para recorrer la aplicación y la consola. Como la
pantalla del equipo estaba bloqueada y el navegador visible no dibuja (ni capturas ni gráficas), las imágenes finales
se tomaron con Playwright en modo headless. El navegador no tenía sesión de Red Hat, así que la consola es la misma
consola web de OpenShift 4.22 (`quay.io/openshift/origin-console:4.22`, marca OKD) ejecutada en `127.0.0.1` y
conectada al Sandbox con el token de `oc`; por eso arriba dice «Autenticación desactivada». Esa consola no llega al
monitoreo del clúster (el token de usuario recibe 403 de Thanos), y por eso las métricas se muestran con el
Prometheus de la propia aplicación (`10`–`12`). `01` y `02` muestran los dos arreglos validados antes de unir a
`main` (bloqueo por intentos y motivo del DOCX); el resto es del despliegue final con las imágenes de GHCR.
