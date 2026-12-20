# E5 — Resiliencia y carga en OpenShift Developer Sandbox (2026-12-20)

Repetición de [E5 de k3d](../k3d-microservicios/README.md) contra la aplicación desplegada en el
Developer Sandbox (`emil2245-dev`, clúster `rm1`, AWS us-east-1), solo por la ruta pública
`https://propuestas-emil2245-dev.apps.rm1.0a51.p1.openshiftapps.com`. Metas: errores < 1 % y p95 < 2 s.
Un 409 o un 5xx cuentan como fallo.

> **Límites.** La latencia incluye la ida y vuelta por internet desde la laptop del autor hasta el
> Sandbox (**~0,29 s** de mediana por petición a `/api/v1/config/display`, 0,28–0,35 s en 10 pruebas con
> `curl -w '%{time_total}'`). El Sandbox es compartido y su router, la red pública y el apagado de 12 h
> no los controlamos. Estos resultados **no son comparables** con los de k3d (laptop) ni con los del
> laboratorio. La carga es ligera: demuestra escalado y recuperación, no la capacidad máxima.

## Entorno

| | |
|---|---|
| Generador | k6 en la laptop del autor (Fedora, 32 GB), `nice -n 19`, bajo los candados de turno y del clúster y el vigilante de memoria. **Todas las corridas se hicieron sin ningún clúster local (k3d/podman) corriendo**: se comprobó con `podman ps` antes de cada una (el arnés esperó a que el otro agente lo apagara) |
| Clúster | OpenShift Developer Sandbox, proyecto `emil2245-dev`; los nodos no son visibles para la cuenta (`nodes is forbidden`) |
| Cuota `compute-deploy` | límites CPU 30, memoria 30 GiB; solicitudes CPU 3, memoria 30 GiB. En reposo: solicitudes 830m CPU y 1600 Mi, límites 10 CPU y 4352 Mi. La CPU solicitada era la cuota más ajustada: con Core en 4 y Documentos en 2 cupo sin rechazos |
| Imágenes | core y documentos `f519cfb`, web `2976fe8` |
| Réplicas | Core 2 a 4 por CPU al 60 % (HPA del overlay), Documentos 1 (2 solo en la prueba de exportaciones), web 1 |
| Métricas | Prometheus del proyecto (por `port-forward`), HPA y `kubectl top` |

## Método

El de k3d (`tests/run-hpa.sh`, `tests/resiliencia.sh`, `tests/exportaciones.sh`), sin cambios, con
`CONTEXTO`, `NAMESPACE` y `APP` apuntando a OpenShift (ver `docs/runbook.md`). Escalado: calentamiento 90 s
con 5 usuarios y luego 40 usuarios con 2 lecturas extra del presupuesto grande. Caídas y actualizaciones:
20 usuarios, 7 min. Exportaciones: 5 y 10 simultáneas, 3 rondas, Documentos en 1 y 2 réplicas.

## Resultados

| Prueba | Peticiones | Errores | p95 | Réplicas y tiempos |
|---|---:|---:|---:|---|
| Escalado (`escalado/`) | 23 564 | 4 (0,017 %) | 292 ms | Core 2 → **4**; CPU HPA hasta 164 %; réplica nueva deseada a los 47 s y **lista a los 60 s**; vuelta a 2 a los **104 s** del fin de k6 |
| Repetición (`escalado-repeticion/`) | 23 421 | 4 (0,017 %) | 292 ms | 2 → **4**; CPU hasta 115 %; deseada a los 86 s, lista a los **99 s**; vuelta a 2 a los **85 s** |
| Caídas, 20 usuarios (`caidas/`) | 16 121 | 44 (0,27 %) | 287 ms | Ver eventos |
| Actualizaciones, 20 usuarios (`actualizaciones/`) | 16 535 | 3 (0,018 %) | 287 ms | Ver eventos |

Metas cumplidas en las cuatro corridas. Los fallos «código 0» (error 1220 de k6: conexión reiniciada o
cortada) son de la ruta pública y no se concentran en ningún evento; el máximo de 30 s es un solo
reintento de conexión. Sin reinicios de pods en escalado ni caídas.

**Eventos**

| Evento | Listo de nuevo | Fallos | Nota |
|---|---:|---:|---|
| Borrar un pod de Core | 12 s | 0 | La otra réplica atendió todo |
| Borrar el pod de Documentos (1 réplica) | 12 s | 7 (6 × 503 `exportar`, 1 conexión cortada) | 503 claro y reintentable mientras arranca el reemplazo |
| Borrar el pod de web (1 réplica) | 5 s | 33 (503 del router) | La API no se ve afectada |
| `rollout restart` de Core | 32 s | 2 (conexiones cortadas, 0 de 5xx) | |
| `rollout restart` de Documentos | 12 s | 1 (conexión cortada) | |

**Exportaciones pesadas simultáneas** (`exportaciones/`)

| Documentos | Simultáneas | Peticiones | Errores | p95 | Máximo | Mem. máx. Core / Documentos (`kubectl top`) |
|---:|---:|---:|---:|---:|---:|---|
| 1 | 5 | 29 | 1 (3,4 %) | 8,2 s | 30,1 s | 542 / 555 MiB |
| 1 | 10 | 58 | 2 (3,4 %) | 11,8 s | 30,3 s | 569 / 495 MiB |
| 2 | 5 | 28 | 2 (7,1 %) | 25,8 s | 30,1 s | 518 / 525 MiB |
| 2 | 10 | 60 | 0 | 7,6 s | 8,9 s | 577 / 528 MiB |

Sin reinicios ni OOM (`exportaciones/resumen.json`); JVM de Documentos hasta 410 MiB. **La meta de
p95 < 2 s no se cumple** (la generación hace cola, igual que en k3d, y aquí se suman la subida y la
descarga por internet), y las tasas de error de 3,4 % y 7,1 % salen de peticiones POST de exportación
que el router o la red cortaron (`read: connection reset by peer`, error 1220; una vez 503) durante la
espera. No se ajustó nada; se anota como hallazgo. Documentos quedó en 1 réplica.

Al terminar: Core en 2 réplicas, Documentos en 1, y `tests/e2e-export.sh` contra OpenShift con 0 fallos.

## Incidencias

- Primer intento de `actualizaciones` abortado por una conexión reiniciada en el `setup` de k6 (antes de
  empezar la carga): se conserva en `actualizaciones-intento-fallido-setup/` y se repitió completo.
  Puede haber quedado un proyecto de carga sin borrar de ese setup.
- `kubectl top` y Prometheus muestrean cada 10–15 s.

## Comparación breve con k3d

- El escalado es parecido (2 → 4, réplica lista en 60–99 s frente a 80 s; vuelta a 2 en 85–104 s frente
  a 94–104 s) con menos peticiones (23 500 frente a 34 200) por la latencia de red.
- p95 de 0,29 s frente a 8 ms: es el viaje por internet (~0,29 s), no el servidor.
- Aparecen fallos de red (0,02 %) que en k3d no existen.
- Exportaciones: peor que en k3d (p95 de 7,6 a 25,8 s frente a 1,9 a 4,8 s) y con conexiones cortadas.

## Archivos

Mismos que en k3d (`k6-resumen.json`, `k6-salida.txt`, `linea-de-tiempo.csv`/`.svg`, `marcas.json`,
`resumen.json`, `eventos.csv`, `prometheus/`); además, `<prueba>.log` y `openshift-up.log` con la salida
de cada script. No se guardan claves.
