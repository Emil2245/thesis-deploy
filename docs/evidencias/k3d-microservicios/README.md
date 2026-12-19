# E5 — Resiliencia y carga en k3d (2026-12-18)

Pruebas de la etapa E5 del plan «microservicios en k3d» contra la aplicación en
`http://propuestas.localhost:8090`, solo por el ingress. Metas: **menos de 1 % de errores y p95 por
debajo de 2 s**. Un 409 o un 5xx cuentan como fallo: k6 exige el código esperado en cada petición.

> **Límite.** k6 y el clúster comparten la misma laptop, que el autor seguía usando. La carga es
> ligera a propósito: demuestra el escalado, la recuperación y la ausencia de cortes, no la capacidad
> máxima. Estos resultados **no son comparables** con los del laboratorio Xeon ni con los de Floci.

## Entorno

| | |
|---|---|
| Equipo | Intel Core Ultra 7 155U (14 hilos), 32 GB de RAM (31 GiB) y 8 GiB de swap; Fedora, kernel 7.3.8 |
| Clúster | k3d 5.9.0 con k3s v1.37.1+k3s1: 1 servidor y 2 agentes, contenedores de Docker 29.10.1 en la misma laptop |
| Imágenes | core y documentos `cf640e0`, web `eda46c1` (corridas finales) |
| Réplicas | Core de 2 a 4 por CPU al 60 % (HPA del overlay local; la base conserva 2–6), Documentos 1, web 1 |
| Recursos | sin cambios: Core 250m/384Mi (límite 768Mi), Documentos 100m/256Mi (límite 768Mi) |
| Generador | k6 2.4.0 con `nice -n 19`, bajo los candados de turno y del clúster |
| Métricas | Prometheus 3.17.0 del clúster (por `port-forward`), HPA y `kubectl top` |
| Memoria libre | se exigió ≥ 6 GB y swap ≤ 50 % antes de cada corrida; la mínima medida fue 15 080 MiB. El vigilante (aborta por debajo de 3 GB) no actuó nunca |

## Método

- **Usuario de carga** (`tests/load/common.js`): la cuenta sembrada `john@uce.edu.ec` (clave leída del
  Secret `core`, solo en el entorno de k6). El setup crea un proyecto exportable por API (4 insumos,
  6 APUs con especificación, 2 capítulos, 6 rubros y cronograma completo) y el teardown lo borra.
  Cada usuario inicia sesión una vez y luego, en cada iteración: carga la web (`/`), lista proyectos,
  lee un presupuesto (el creado o el sembrado de 298 APUs, al 50 %), su lista de APUs y uno de ellos;
  con probabilidad 0,1 exporta uno de los 8 formatos del proyecto creado (POST con clave UUIDv7 nueva
  y descarga por el ticket). Pausa de 1 a 3 s.
- **Escalado** (`tests/run-hpa.sh`): primero calienta la JVM de Core con 5 usuarios durante 90 s, sin
  contarlo (`calentamiento/`), y espera a que Core esté en 2 réplicas. Luego 0→40 usuarios en 1 min,
  3 min a 40 y bajada en 1 min, con 2 lecturas extra del presupuesto de 298 APUs por iteración
  (`LECTURAS_GRANDES=2`) para que pese más en la CPU de Core. Línea de tiempo cada 10 s
  (`tests/record-timeline.sh`) hasta que Core vuelve a 2 réplicas.
- **Caídas y actualizaciones** (`tests/resiliencia.sh`): 20 usuarios constantes durante 7 min; tras
  60 s, un evento cada vez (borrar el pod, o `rollout restart`), espera a que el servicio esté listo
  y observa 45 s más. Los fallos de k6 se asignan al evento por su hora.
- **Exportaciones simultáneas** (`tests/exportaciones.sh`): 5 y 10 usuarios a la vez, 3 exportaciones
  cada uno, de los formatos más pesados (APUs del presupuesto de 298 rubros en PDF, ~0,9 MB, y en
  XLSX por pestañas, ~0,5 MB), con Documentos en 1 y en 2 réplicas.

## Resultados (corridas finales, imágenes `cf640e0`)

| Prueba | Peticiones | Errores | p95 | Resultado |
|---|---:|---:|---:|---|
| Escalado, JVM caliente, 40 usuarios (`escalado/`) | 34 218 | 0 (0 %) | 7,7 ms | Core 2 → **4** réplicas (el máximo local). CPU del HPA hasta 120 %. Primera réplica nueva deseada a los 70 s del inicio de la carga y lista a los **80 s**. Vuelta a 2 réplicas **104 s** después del fin de k6 |
| Repetición seguida (`escalado-repeticion/`) | 34 020 | 0 (0 %) | 7,8 ms | 2 → **4** réplicas. CPU hasta 186 %. Deseada a los 70 s, lista a los **80 s**. Vuelta a 2 a los **94 s** |
| Caídas, 20 usuarios | 21 638 | 25 (0,12 %) | 9,5 ms | Ver tabla de eventos |
| Actualizaciones, 20 usuarios | 21 523 | 0 (0 %) | 11,0 ms | Ver tabla de eventos |

Las metas (errores < 1 %, p95 < 2 s) se cumplen en todas las corridas con carga de usuarios, y en
las dos de escalado seguidas Core sube a 4 y vuelve a 2. Sin reinicios.

**Bajada del HPA.** En las dos corridas calientes, con 4 réplicas la CPU se quedó cerca del 60 %
durante la meseta, así que el HPA mantuvo las 4. Al bajar la carga, la estabilización de 120 s retrasa
la bajada: 4 → 3 y luego 3 → 2, entre 94 y 104 s después del fin de k6 (que incluye el minuto de
bajada de usuarios).

**JVM fría frente a caliente (hallazgo).** La escala depende mucho de lo caliente que esté la JVM:

| Corrida | JVM | Usuarios | Lecturas extra | Peticiones | CPU máx. HPA | Réplicas máx. |
|---|---|---:|---:|---:|---:|---:|
| `escalado-jvm-fria/` | recién desplegada | 20 | 0 | 12 254 | 98 % | 4 |
| Verificación del coordinador | horas arriba | 20 | 0 | 12 384 | 57 % | 2 (no escaló) |
| `escalado-40u-caliente-1/` | 5 usuarios, 90 s | 40 | 0 | 24 569 | 148 % | 4 |
| `escalado-40u-caliente-2/` | caliente tras la anterior | 40 | 0 | 24 786 | 57 % | 2 (no escaló) |
| `escalado/`, `escalado-repeticion/` | 5 usuarios, 90 s | 40 | 2 | 34 218 / 34 020 | 120 % / 186 % | 4 / 4 |

Con la JVM recién desplegada, el JIT compilando y el código aún interpretado consumen mucha más CPU
por petición: 20 usuarios bastaban para escalar. Con la JVM ya caliente, la misma carga (y aun 40
usuarios con el perfil ligero) se queda por debajo del 60 % y el HPA no escala, o escala solo si la
JVM está a medio calentar. Por eso la medición se hace con la JVM caliente y una carga más pesada por
usuario. En las corridas calientes, la CPU sube por encima del 100 % justo cuando llegan las réplicas
nuevas, que arrancan frías.

**Eventos**

| Evento | Listo de nuevo | Fallos | Explicación |
|---|---:|---:|---|
| Borrar un pod de Core (2 réplicas) | 7 s | **0** | La otra réplica atendió todo; `preStop` de 10 s y la sonda de preparación sacan el pod del ingress antes de cerrar. Al quedarse sola, su CPU subió al 130 % del request y el HPA pasó a 4 réplicas. El PDB (`minAvailable: 1`) no interviene en un `delete pod` (solo en desalojos) |
| Borrar el pod de Documentos (1 réplica) | 6 s | 5 exportaciones (503) | Con una sola réplica no hay a quién enviar la exportación hasta que arranca la nueva. Core responde **503 `documentos-no-disponible`** (error claro y reintentable); el resto de la aplicación siguió sin fallos. Fallos entre 1,0 y 5,4 s tras el borrado |
| Borrar el pod de web (1 réplica) | 2 s | 20 cargas de `/` (503 del ingress) | El ingress se queda sin destino hasta que la réplica nueva está lista y la ve: fallos entre 0,9 y 2,8 s. La API no se ve afectada |
| `rollout restart` de Core | 27 s | **0** | `maxSurge: 1`, `maxUnavailable: 0`, preparación y `preStop` |
| `rollout restart` de Documentos | 5 s | **0** | La réplica nueva está lista antes de retirar la vieja |

No se cambiaron las réplicas de Documentos ni de web para ocultar sus cortes: con 1 réplica, borrar el
pod corta su servicio durante el arranque del reemplazo (unos 5 s y 2 s).

**Exportaciones pesadas simultáneas** (`exportaciones/`)

| Documentos | Simultáneas | Peticiones | Errores | p95 | Máximo | Memoria máx. Core / Documentos (`kubectl top`) |
|---:|---:|---:|---:|---:|---:|---|
| 1 | 5 | 30 | 0 | 4,76 s | 5,34 s | 360 / 118 MiB |
| 1 | 10 | 60 | 0 | 2,76 s | 3,33 s | 476 / 492 MiB |
| 2 | 5 | 30 | 0 | 2,86 s | 3,96 s | 508 / 477 MiB |
| 2 | 10 | 60 | 0 | 1,93 s | 2,61 s | 541 / 569 MiB |

**Sin reinicios** de Core ni de Documentos (`exportaciones/resumen.json`). Memoria de la JVM según
Prometheus: hasta 402 MiB en Core y 307 MiB en Documentos (heap + no heap). Al terminar, Documentos
volvió a 1 réplica. La meta de p95 < 2 s **no se cumple** en esta ráfaga salvo con 2 réplicas y 10 a
la vez; la causa es la cola: cada réplica genera 2 documentos a la vez y generar los APUs de 298
rubros tarda alrededor de 1 s (XLSX) aislado, así que la 5.ª exportación espera turno. La primera
fila incluye además el calentamiento de la JVM tras el despliegue. La meta se fijó para la carga de
usuarios, que sí la cumple; aquí se anota el incumplimiento con su causa y no se ajusta.

## Fallos encontrados y corrección

| Fallo | Evidencia | Corrección |
|---|---|---|
| Al borrar el pod de Documentos, la exportación del **cronograma** daba **500** (las de presupuesto y APUs ya daban 503 desde E4) | `caidas-imagen-1f6a105/`: 2 × 500 en `CronogramaExportPostResource` (reconciliación sin capturar) | Backend `f099268`: 503 `documentos-no-disponible` también en el cronograma, con su prueba en `CronogramaExportResourceIT`. `caidas-imagen-f099268/` y `caidas/`: solo 503 |
| Con 10 exportaciones pesadas a la vez, **Core y Documentos morían por memoria** (OOMKilled: Core una vez y Documentos tres, también con 2 réplicas) y fallaban todas las exportaciones de la ráfaga (502/503) | `exportaciones-imagen-f099268-oom/` (`resumen.json`: `OOMKilled`) | Dos causas. (1) La JVM tenía el heap al 75 % del límite (576 MiB de 768): heap, metaspace (~120 MiB en Core), código, hilos y memoria nativa superaban el límite y el kernel mataba el pod. Con el heap al 50 % (prueba intermedia, `exportaciones-heap50-sin-limite/`) Core aguantó, pero Documentos murió por `OutOfMemoryError: Java heap space`: (2) cada generación arma el archivo entero en memoria y no había límite de concurrencia. Backend `9b140cd`: como máximo 2 generaciones por réplica (`DOCUMENTOS_GENERACION_CONCURRENCIA`), las demás esperan turno hasta 15 s y si no, 503 con `Retry-After`; prueba `LimiteGeneracionTest`. Backend `cf640e0`: `MaxRAMPercentage=50` en las dos imágenes. Los recursos de los pods no se cambiaron. `exportaciones/`: 0 errores y 0 reinicios |

En las actualizaciones bajo carga no hubo cortes en Core (0 fallos en las dos corridas), así que no
hizo falta tocar sondas, `preStop` ni el cierre de Quarkus.

## Archivos

Cada carpeta de prueba tiene `k6-resumen.json` (resumen de k6), `k6-salida.txt` (salida de k6, con una
línea `FALLO <hora> <petición> <código>` por fallo), `linea-de-tiempo.csv` (cada 10 s: CPU y réplicas
deseadas del HPA, réplicas de Core del Deployment y listas, Core en UP según Prometheus, réplicas listas
de Documentos y web, y memoria máxima de sus pods según `kubectl top`), `linea-de-tiempo.svg` (gráfico),
`marcas.json` (horas, reinicios y memoria libre mínima), `resumen.json` (lo calculado por
`tests/load/analizar.py`), `eventos.csv` (caídas y actualizaciones) y `prometheus/` (las consultas en
`consultas.txt` y su resultado en JSON, paso de 10 s).

| Carpeta | Contenido |
|---|---|
| `escalado/`, `escalado-repeticion/` | Escalado final con la JVM caliente, dos corridas seguidas (con su `calentamiento/`, que no se cuenta) |
| `caidas/`, `actualizaciones/`, `exportaciones/` | Corridas finales (imágenes `cf640e0`) |
| `escalado-jvm-fria/` | Escalado con 20 usuarios y la JVM recién desplegada (`cf640e0`) |
| `escalado-40u-caliente-1/`, `escalado-40u-caliente-2/` | 40 usuarios con el perfil ligero y la JVM caliente: una escala y la otra no |
| `escalado-imagen-1f6a105/` | Primera corrida de escalado, antes de las correcciones: mismos resultados (0 errores, p95 10,2 ms, 2 → 4 réplicas, lista a los 80 s, vuelta a 2 a los 43 s) |
| `caidas-imagen-1f6a105/` | Caídas con el 500 del cronograma |
| `caidas-imagen-f099268/`, `actualizaciones-imagen-f099268/` | Caídas y actualizaciones tras corregir el 500 (heap al 75 %) |
| `exportaciones-imagen-f099268-oom/` | Ráfaga de exportaciones con los OOMKilled |
| `exportaciones-heap50-sin-limite/` | Prueba intermedia: heap al 50 % (variable puesta a mano) sin límite de generaciones; Core sin reinicios, Documentos muere por `OutOfMemoryError` (2 reinicios) |

No se guardan claves ni tokens: la clave de la cuenta sembrada solo vive en el entorno de k6.

## Lo que no se comprobó

- La capacidad máxima: la carga es ligera y comparte la CPU con el clúster y con el uso normal de la
  laptop.
- Documentos no tiene `preStop`. Sus dos actualizaciones bajo carga no dieron fallos, pero con unas
  0,8 exportaciones por segundo solo pasaron unas pocas durante el cambio de pod: la ausencia de
  carrera no está demostrada.
- El efecto del PDB ante desalojos (`kubectl drain`): se borraron pods, que el PDB no limita.
- `kubectl top` y Prometheus muestrean cada 10–15 s; un pico de memoria más corto puede no aparecer.
  La ausencia de reinicios sí está comprobada.

## Seguridad de las imágenes (E7, 2026-12-18)

`tests/security-scans.sh` en `seguridad/`: Trivy HIGH y CRITICAL de las imágenes en uso, Pod Security
«restricted» en seco (sin avisos) y usuario de cada pod (`1000730000`, `runAsNonRoot`). En
`seguridad/antes-bases-e6/`, el mismo escaneo con las bases anteriores (etiquetas móviles sin digest).

| Imagen | Antes (core y documentos `d31c00e`, web `eda46c1`) | Después (core y documentos `3ef5ae8`, web `54c831a`) |
|---|---|---|
| core | 18 HIGH, 0 CRITICAL | 7 HIGH, 0 CRITICAL, todos sin versión corregida |
| documentos | 18 HIGH, 0 CRITICAL | 7 HIGH, 0 CRITICAL, todos sin versión corregida |
| web | 34 HIGH, 5 CRITICAL | 0 |

Quedan en core y documentos, sin corrección publicada en UBI 9: `cups-libs` (CVE-2026-34990) y
`java-25-openjdk-headless`/`crypto-adapter` (CVE-2026-91403), que el JDK exige; `krb5-libs`
(CVE-2026-137717, CVE-2026-144715); `expat` (CVE-2026-76641); y `python3-pip-wheel` (CVE-2026-136440), que
exige `python3-libs`. Python no se puede quitar: lo piden `crypto-policies-scripts`, NSS y el JDK.
