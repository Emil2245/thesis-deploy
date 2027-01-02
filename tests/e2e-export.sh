#!/usr/bin/env bash
# Exportación de punta a punta contra la aplicación ya levantada (scripts/local-up.sh), solo por la
# API pública: dos cuentas nuevas verificadas con el correo de Mailpit, un proyecto con dos APUs
# (con especificaciones técnicas), dos capítulos y un cronograma completo; los 8 formatos con su
# ticket de un solo uso; idempotencia; y acceso ajeno, ticket inválido, vencido y objeto vencido.
# Abre cada archivo y compara sus totales con los de la API. Borra el proyecto al terminar; las
# cuentas (e2e-*@example.test) quedan. No imprime claves, tokens ni tickets.
#   APP=http://otro:puerto CONTEXTO=otro NAMESPACE=otro tests/e2e-export.sh
#   SALIDA=/ruta tests/e2e-export.sh   conserva los archivos descargados
#   COMPOSE=compose.yaml APP=http://localhost:18080 tests/e2e-export.sh   contra la reserva de Compose
#     (Mailpit en MAILPIT, por defecto http://127.0.0.1:18025, y la base con docker compose exec)
# Requiere curl, jq, kubectl (Mailpit y la base, por port-forward y exec) o docker con COMPOSE, python3,
# pdftotext y pdfinfo.
set -uo pipefail
export PATH="$HOME/.local/bin:$PATH"
APP="${APP:-http://propuestas.localhost:${PUERTO:-8090}}"
B="$APP/api/v1"
K=(kubectl --context "${CONTEXTO:-k3d-propuestas}" -n "${NAMESPACE:-propuestas}")
FALLOS=0
TMP="$(mktemp -d)"
chmod 700 "$TMP"
OUT="${SALIDA:-$TMP/archivos}"
mkdir -p "$OUT"
PF=""
limpiar() { [ -n "$PF" ] && kill "$PF" 2>/dev/null; rm -rf "$TMP"; }
trap limpiar EXIT

ok() { # descripción, obtenido, esperado
  if [ "$2" = "$3" ]; then echo "OK    $1"; else echo "FALLA $1: esperado «$3», obtenido «$2»"; FALLOS=$((FALLOS + 1)); fi
}
uuid7() { python3 -I -c 'import os,time;b=bytearray(int(time.time()*1000).to_bytes(6,"big")+os.urandom(10));b[6]=b[6]&15|112;b[8]=b[8]&63|128;h=b.hex();print("-".join((h[:8],h[8:12],h[12:16],h[16:20],h[20:])))'; }
# El token va a curl por un archivo de configuración con permisos 600, nunca como argumento.
cabecera() { printf 'header = "Authorization: Bearer %s"\n' "$2" >"$TMP/auth-$1"; }
# api CUENTA MÉTODO RUTA [CUERPO] [CABECERA_EXTRA] -> RC (código) y RB (cuerpo, también en $TMP/rb)
api() {
  RC="$(curl -s -o "$TMP/rb" -w '%{http_code}' -K "$TMP/auth-$1" -H 'Content-Type: application/json' \
    ${5:+-H "$5"} -X "$2" "$B$3" ${4:+--data "$4"})"
  RB="$(cat "$TMP/rb")"
}
if [ -n "${COMPOSE:-}" ]; then
  sql() { docker compose -f "$COMPOSE" exec -T postgres psql -U propuestas -d propuestas -Atqc "$1" 2>/dev/null </dev/null; }
else
  sql() { "${K[@]}" exec postgres-0 -- psql -U propuestas -d propuestas -Atqc "$1" 2>/dev/null </dev/null; }
fi

echo "== Cuentas nuevas, verificadas con el correo de Mailpit [$SECONDS s]"
if [ -n "${COMPOSE:-}" ]; then
  MP="${MAILPIT:-http://127.0.0.1:18025}/api/v1"
else
  PUERTO_MAILPIT=$((20000 + RANDOM % 20000))
  "${K[@]}" port-forward svc/mailpit "$PUERTO_MAILPIT:8025" >/dev/null 2>&1 &
  PF=$!
  MP="http://127.0.0.1:$PUERTO_MAILPIT/api/v1"
fi
MARCA="$(date +%s)-$RANDOM"
cuenta() { # nombre -> deja el token en $TMP/auth-<nombre>
  local email="e2e-$1-$MARCA@example.test" id="" token
  CLAVE="E2e$(openssl rand -hex 12)x9" jq -n --arg e "$email" --arg n "E2E $1" \
    '{nombre: $n, email: $e, password: env.CLAVE, passwordConfirmacion: env.CLAVE, aceptaPolitica: true}' >"$TMP/registro-$1"
  ok "registro de $1" "$(curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' --data @"$TMP/registro-$1" "$B/auth/registro")" 201
  for _ in $(seq 20); do
    id="$(curl -s "$MP/search?query=to:$email" 2>/dev/null | jq -r '.messages[0].ID // empty' 2>/dev/null)"
    [ -n "$id" ] && break
    sleep 1
  done
  ok "llega a Mailpit el correo de verificación de $1" "$([ -n "$id" ] && echo sí)" sí
  token="$(curl -s "$MP/message/$id" | jq -r '.Text' | grep -o 'verificar-email?token=[A-Za-z0-9_-]*' | head -1 | cut -d= -f2)"
  ok "verificación de $1" "$(jq -n --arg t "$token" '{token: $t}' |
    curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' --data @- "$B/auth/verificar-email")" 204
  jq '{email, password}' "$TMP/registro-$1" |
    curl -s -o "$TMP/login-$1" -w '%{http_code}' -H 'Content-Type: application/json' --data @- "$B/auth/login" >"$TMP/codigo"
  ok "inicio de sesión de $1" "$(cat "$TMP/codigo")" 200
  cabecera "$1" "$(jq -r '.accessToken // empty' "$TMP/login-$1")"
  rm -f "$TMP/registro-$1" "$TMP/login-$1"
}
cuenta duena
cuenta ajena
kill "$PF" 2>/dev/null
PF=""

echo "== Datos de la exportación [$SECONDS s]"
api duena POST /proyectos "{\"nombreProyecto\":\"E2E k3d $MARCA\",\"anio\":2026,\"fechaInicio\":\"2026-01-05\",\"plazoEjecucion\":3,\"plazoUnidad\":\"MES\",\"direccionInstitucional\":\"UCE\"}"
ok "proyecto creado" "$RC" 201
PRY="$(jq -r .id <<<"$RB")"
api duena GET "/proyectos/$PRY/presupuestos"
PR="$(jq -r 'map(select(.esVigente))[0].presupuestoId' <<<"$RB")"
api duena PUT "/proyectos/$PRY/ci" '{"porcentajeIndirecto":0.1800,"ciIndividualHabilitado":false}'
ok "CI del proyecto 18 %" "$RC" 200
declare -A INS
for t in MATERIAL:5.25 MANO_OBRA:4.13 EQUIPO:12.50 TRANSPORTE:0.35; do
  api duena POST "/proyectos/$PRY/insumos" "{\"codigo\":\"E2E-${t%%:*}\",\"tipo\":\"${t%%:*}\",\"descripcion\":\"Insumo ${t%%:*}\",\"unidad\":\"u\",\"precioUnitario\":\"${t##*:}\"}"
  ok "insumo ${t%%:*}" "$RC" 201
  INS[${t%%:*}]="$(jq -r .id <<<"$RB")"
done
fila() { # apu, sección, cantidad, [rendimiento]
  api duena POST "/apus/$1/detalles" "{\"seccionTipo\":\"$2\",\"insumoId\":\"${INS[$2]}\",\"cantidad\":\"$3\"${4:+,\"rendimiento\":\"$4\"}}"
  ok "fila $2 en el APU" "$RC" 201
}
APUS=()
for n in 1 2; do
  api duena POST "/presupuestos/$PR/apus" "{\"codigo\":\"E2E-APU-$n\",\"descripcion\":\"APU $n de prueba\",\"unidad\":\"m2\"}"
  ok "APU $n creado" "$RC" 201
  APUS+=("$(jq -r .id <<<"$RB")")
done
fila "${APUS[0]}" MATERIAL 1.250000
fila "${APUS[0]}" MANO_OBRA 2.000000 0.350000
fila "${APUS[0]}" EQUIPO 1.000000 0.350000
fila "${APUS[0]}" TRANSPORTE 3.000000
fila "${APUS[1]}" MATERIAL 3.333333
fila "${APUS[1]}" MANO_OBRA 1.000000 0.777000
for n in 1 2; do
  api duena PUT "/apus/${APUS[$((n - 1))]}/especificacion-tecnica" "{\"texto\":\"Especificación E2E del APU $n.\"}"
  ok "especificación técnica del APU $n" "$RC" 200
done
CAPS=()
for n in 1 2; do
  api duena POST "/presupuestos/$PR/capitulos" "{\"descripcion\":\"CAPITULO E2E $n\"}"
  ok "capítulo $n" "$RC" 201
  CAPS+=("$(jq -r ".capitulos[$((n - 1))].id" <<<"$RB")")
done
api duena POST "/presupuestos/$PR/capitulos/${CAPS[0]}/rubros" "{\"apuId\":\"${APUS[0]}\",\"cantidad\":\"12.500000\"}"
ok "rubro 1" "$RC" 201
api duena POST "/presupuestos/$PR/capitulos/${CAPS[1]}/rubros" "{\"apuId\":\"${APUS[1]}\",\"cantidad\":\"7.333000\"}"
ok "rubro 2" "$RC" 201
api duena POST "/presupuestos/$PR/cronograma" '{"unidadTiempo":"SEMANA","numeroPeriodos":4}'
ok "cronograma de 4 semanas" "$RC" 201
CR="$(jq -r .id <<<"$RB")"
PERIODOS=('[1,2,3]' '[2,3,4]')
i=0
for act in $(jq -r '.actividades[].id' <<<"$RB"); do
  api duena PATCH "/cronogramas/$CR/actividades/$act" "{\"operacion\":\"DISTRIBUIR_UNIFORME\",\"periodos\":${PERIODOS[$i]}}"
  ok "actividad $((i + 1)) programada" "$RC" 200
  i=$((i + 1))
done
ok "cronograma completo" "$(jq -r '.estadoDistribucion + " " + .avanceFinal' <<<"$RB")" "COMPLETO 100.00000000"
api duena GET "/presupuestos/$PR/validacion"
ok "presupuesto exportable" "$(jq -r .exportable <<<"$RB")" true

# Totales de la API, guardados tal cual (los decimales se leen en Python como Decimal, no como double).
api duena GET "/presupuestos/$PR"
cp "$TMP/rb" "$TMP/api-presupuesto.json"
api duena GET "/presupuestos/$PR/cronograma"
cp "$TMP/rb" "$TMP/api-cronograma.json"
for n in 1 2; do
  api duena GET "/apus/${APUS[$((n - 1))]}"
  cp "$TMP/rb" "$TMP/api-apu-$n.json"
done
echo "      API: total general $(jq -r .totalGeneral "$TMP/api-presupuesto.json"), cronograma $(jq -r .totalGeneral "$TMP/api-cronograma.json")"

# Comprueba que el archivo no esté dañado y que sus totales coincidan con los de la API. Imprime
# una línea «OK|FALLA descripción» por comprobación.
cat >"$TMP/revisar.py" <<'PY'
import base64, hashlib, json, re, subprocess, sys, zipfile
import xml.etree.ElementTree as ET
from decimal import Decimal, ROUND_HALF_UP

doc, fmt, path, size, sha, tmp = sys.argv[1:7]
def load(n):
    with open(f"{tmp}/{n}", encoding="utf-8") as f:
        return json.load(f, parse_float=Decimal, parse_int=Decimal)
def dec(x): return Decimal(str(x))
def d2(x): return None if x is None else dec(x).quantize(Decimal("0.01"), rounding=ROUND_HALF_UP)
def num(s): return Decimal(s.replace(",", ""))
def check(desc, got, want):
    print(("OK    " if got == want else "FALLA ") + desc + ("" if got == want else f": esperado «{want}», obtenido «{got}»"))

data = open(path, "rb").read()
check("tamaño igual a sizeBytes", str(len(data)), size)
check("SHA-256 igual al de la respuesta", base64.b64encode(hashlib.sha256(data).digest()).decode(), sha)

presupuesto = load("api-presupuesto.json")
cronograma = load("api-cronograma.json")
apus = [load("api-apu-1.json"), load("api-apu-2.json")]
capitulos = presupuesto["capitulos"]

def xlsx(path):
    ns = "{http://schemas.openxmlformats.org/spreadsheetml/2006/main}"
    z = zipfile.ZipFile(path)
    check("xlsx: zip íntegro", z.testzip(), None)
    shared = []
    if "xl/sharedStrings.xml" in z.namelist():
        shared = ["".join(t.text or "" for t in si.iter(ns + "t")) for si in ET.fromstring(z.read("xl/sharedStrings.xml"))]
    rels = ET.fromstring(z.read("xl/_rels/workbook.xml.rels"))
    target = {r.get("Id"): r.get("Target") for r in rels}
    hojas = {}
    for s in ET.fromstring(z.read("xl/workbook.xml")).iter(ns + "sheet"):
        rid = s.get("{http://schemas.openxmlformats.org/officeDocument/2006/relationships}id")
        filas = {}
        for c in ET.fromstring(z.read("xl/" + target[rid].lstrip("/").removeprefix("xl/"))).iter(ns + "c"):
            v, t = c.find(ns + "v"), c.get("t")
            if t == "inlineStr": val = "".join(x.text or "" for x in c.iter(ns + "t"))
            elif v is None: continue
            elif t == "s": val = shared[int(v.text)]
            else: val = v.text
            col, row = re.match(r"([A-Z]+)(\d+)", c.get("r")).groups()
            filas.setdefault(int(row), {})[col] = val
        hojas[s.get("name")] = [filas[k] for k in sorted(filas)]
    return hojas

def fila(filas, **campos):
    for f in filas:
        if all(f.get(k, "").strip() == v for k, v in campos.items()): return f
    return {}

def ultimo_numero(f):
    vals = [v for k, v in sorted(f.items(), key=lambda kv: (len(kv[0]), kv[0])) if re.fullmatch(r"-?[\d.]+(E-?\d+)?", v.strip())]
    return dec(vals[-1]) if vals else None

def pdf(path):
    info = subprocess.run(["pdfinfo", path], capture_output=True, text=True)
    paginas = re.search(r"^Pages:\s+(\d+)", info.stdout, re.M)
    check("pdf: pdfinfo lo abre y tiene páginas", info.returncode == 0 and paginas is not None and int(paginas.group(1)) > 0, True)
    return subprocess.run(["pdftotext", "-layout", path, "-"], capture_output=True, text=True).stdout

def numero_final(linea):
    m = re.search(r"([\d,]+\.\d+)\s*$", linea or "")
    return num(m.group(1)) if m else None

def linea(texto, patron):
    for l in texto.splitlines():
        if re.search(patron, l): return l
    return None

def oferta(texto):
    """La línea del precio lleva el total a 2 decimales y, en letras, los mismos centavos."""
    total = str(d2(presupuesto["totalGeneral"]))
    patron = rf"PRECIO TOTAL DE LA OFERTA: {re.escape(total)}, sin IVA \([^()]+ CON {total[-2:]}/100[^()]*\)"
    return re.search(patron, re.sub(r"\s+", " ", texto)) is not None

if doc == "presupuesto" and fmt == "xlsx":
    filas = next(iter(xlsx(path).values()))
    total = fila(filas, A="TOTAL")
    check("total general igual a la API", dec(total.get("G", "0")), dec(presupuesto["totalGeneral"]))
    check("peso relativo total de 100 %", dec(total.get("H", "0")), dec(100))
    check("precio de la oferta en números y letras", oferta("\n".join(f.get("A", "") for f in filas)), True)
    for c in capitulos:
        check(f"capítulo {c['item']} igual a la API", ultimo_numero(fila(filas, A=c["item"], C=c["descripcion"])), dec(c["total"]))
elif doc == "presupuesto" and fmt == "pdf":
    texto = pdf(path)
    total = re.findall(r"[\d,]+\.\d+", linea(texto, r"^\s*TOTAL\s") or "")
    check("total general igual a la API y peso de 100 % (2 decimales)", [d2(num(n)) for n in total], [d2(presupuesto["totalGeneral"]), d2(100)])
    check("precio de la oferta en números y letras", oferta(texto), True)
    for c in capitulos:
        l = linea(texto, rf"^\s*{re.escape(c['item'])}\s+{re.escape(c['descripcion'])}\s")
        check(f"capítulo {c['item']} igual a la API (2 decimales)", d2(numero_final(l)), d2(c["total"]))
elif doc == "apus" and fmt == "xlsx":
    hojas = xlsx(path)
    check("una hoja por APU", sorted(hojas), sorted(a["codigo"] for a in apus))
    for a in apus:
        filas = hojas.get(a["codigo"], [])
        check(f"costo total de {a['codigo']} igual a la API", ultimo_numero(fila(filas, A="COSTO TOTAL DEL RUBRO")), dec(a["costoTotal"]))
        check(f"costo indirecto de {a['codigo']} igual a la API", ultimo_numero(fila(filas, A="INDIRECTOS Y UTILIDAD %")), dec(a["costoIndirecto"]))
elif doc == "apus" and fmt == "pdf":
    texto = pdf(path)
    for a in apus:
        resto = texto[texto.find(f"Código: {a['codigo']}"):]
        check(f"costo total de {a['codigo']} igual a la API (2 decimales)", numero_final(linea(resto, r"^\s*COSTO TOTAL DEL RUBRO\s")), d2(a["costoTotal"]))
elif doc == "especificaciones-tecnicas":
    z = zipfile.ZipFile(path)
    check("docx: zip íntegro", z.testzip(), None)
    cuerpo = "".join(t.text or "" for t in ET.fromstring(z.read("word/document.xml")).iter(
        "{http://schemas.openxmlformats.org/wordprocessingml/2006/main}t"))
    for n, a in enumerate(apus, 1):
        check(f"docx: incluye {a['codigo']} y su especificación", a["codigo"] in cuerpo and f"Especificación E2E del APU {n}." in cuerpo, True)
elif doc == "cronograma" and fmt == "xlsx":
    filas = next(iter(xlsx(path).values()))
    # El cronograma cierra cada acumulado a 2 decimales (plan 047 del backend).
    check("total del cronograma igual a la API (2 decimales)", ultimo_numero(fila(filas, A="INVERSIÓN ACUMULADA")), d2(cronograma["totalGeneral"]))
    for c in capitulos:
        check(f"capítulo {c['item']} igual a la API", ultimo_numero(fila(filas, A=f"Cap. {c['item']}")), dec(c["total"]))
elif doc == "cronograma" and fmt == "pdf":
    texto = pdf(path)
    check("total del cronograma igual a la API (2 decimales)", numero_final(linea(texto, r"^\s*INVERSIÓN ACUMULADA\s")), d2(cronograma["totalGeneral"]))
elif doc == "cronograma" and fmt == "mspdi":
    ns = "{http://schemas.microsoft.com/project/2007}"
    raiz = ET.fromstring(data)
    check("mspdi: XML válido con el espacio de nombres de Project 2007", raiz.tag, ns + "Project")
    tareas = raiz.findall(f"{ns}Tasks/{ns}Task")
    check("una tarea por actividad", len(tareas), len(cronograma["actividades"]))
    # Project guarda los importes en centésimas de la moneda: 246.80 va como 24680.
    check("suma de los costos (en centésimas) igual al total del cronograma",
          sum(dec(t.findtext(ns + "Cost")) for t in tareas), dec(cronograma["totalGeneral"]) * 100)
    # Semanas desde el lunes 2026-01-05: actividad 1 en 1–3 y actividad 2 en 2–4; nada ejecutado.
    check("fechas de las tareas según sus semanas activas",
          [(t.findtext(ns + "Start")[:10], t.findtext(ns + "Finish")[:10], t.findtext(ns + "Duration")) for t in tareas],
          [("2026-01-05", "2026-01-26", "PT120H0M0S"), ("2026-01-12", "2026-02-02", "PT120H0M0S")])
    # «Debe comenzar el» (2) con su fecha: sin esto, el programa mueve las tareas al inicio al recalcular.
    check("cada tarea fija su fecha de inicio",
          [(t.findtext(ns + "ConstraintType"), t.findtext(ns + "ConstraintDate")) for t in tareas],
          [("2", t.findtext(ns + "Start")) for t in tareas])
    check("sin avance real", sorted({t.findtext(ns + "PercentComplete") for t in tareas}), ["0"])
else:
    check("formato conocido", f"{doc} {fmt}", "")
PY

echo "== Los 8 formatos, con ticket de un solo uso [$SECONDS s]"
ESPECIFICACIONES='presupuesto|{"formato":"xlsx"}|xlsx
presupuesto|{"formato":"pdf","orientacion":"vertical"}|pdf
apus|{"formato":"xlsx","layout":"pestanas"}|xlsx
apus|{"formato":"pdf"}|pdf
especificaciones-tecnicas|{"formato":"docx","titulo1":"ESPECIFICACIONES TECNICAS","titulo2":"E2E k3d"}|docx
cronograma|{"formato":"xlsx"}|xlsx
cronograma|{"formato":"pdf","papel":"a4"}|pdf
cronograma|{"formato":"mspdi"}|xml'
exportar() { # cuenta, documento, cuerpo, clave
  api "$1" POST "/documentos/$2/$PR/exportaciones" "$3" "Idempotency-Key: $4"
}
descargar() { # ruta relativa del ticket, archivo -> código
  curl -s -o "$2" -D "$2.cabeceras" -w '%{http_code}' "$APP$1"
}
correctos=0
while IFS='|' read -r doc cuerpo ext; do
  fmt="$(jq -r .formato <<<"$cuerpo")"
  nombre="$doc-$fmt"
  echo "  -- $nombre"
  exportar duena "$doc" "$cuerpo" "$(uuid7)"
  ok "$nombre: POST" "$RC" 200
  [ "$RC" = 200 ] || { echo "      $RB" | head -c 300; echo; continue; }
  url="$(jq -r .downloadUrl <<<"$RB")"
  ok "$nombre: la URL es del propio Core" "$(grep -c '^/api/v1/documentos/descargas/' <<<"$url")" 1
  archivo="$OUT/$nombre.$ext"
  ok "$nombre: descarga con el ticket" "$(descargar "$url" "$archivo")" 200
  ok "$nombre: Content-Type de la respuesta" "$(grep -i '^content-type:' "$archivo.cabeceras" | cut -d' ' -f2- | tr -d '\r')" "$(jq -r .mediaType <<<"$RB")"
  ok "$nombre: como adjunto, sin caché ni referer" \
    "$(grep -ciE '^(content-disposition: attachment|cache-control: no-store|referrer-policy: no-referrer)' "$archivo.cabeceras")" 3
  ok "$nombre: segundo uso del ticket rechazado" "$(descargar "$url" "$TMP/reuso")" 404
  salida="$(python3 -I "$TMP/revisar.py" "$doc" "$fmt" "$archivo" "$(jq -r .sizeBytes <<<"$RB")" "$(jq -r .sha256 <<<"$RB")" "$TMP" 2>&1)"
  # shellcheck disable=SC2001 # el prefijo va solo en las líneas OK/FALLA: hace falta sed
  sed "s/^\(OK   \|FALLA\) /\1 $nombre: /" <<<"$salida"
  malos="$(grep -vc '^OK ' <<<"$salida")"
  FALLOS=$((FALLOS + malos))
  [ "$malos" = 0 ] && correctos=$((correctos + 1))
  rm -f "$archivo.cabeceras"
done <<<"$ESPECIFICACIONES"
ok "formatos exportados, descargados y con totales iguales a la API" "$correctos de 8" "8 de 8"

echo "== Idempotencia [$SECONDS s]"
CLAVE_IDEM="$(uuid7)"
exportar duena presupuesto '{"formato":"xlsx"}' "$CLAVE_IDEM"
ok "primera petición" "$RC" 200
primera="$RB"
exportar duena presupuesto '{"formato":"xlsx"}' "$CLAVE_IDEM"
ok "misma clave y mismo cuerpo: 200" "$RC" 200
ok "misma operación, mismo archivo" "$(jq -r '.operationId + " " + .sha256 + " " + .filename' <<<"$RB")" \
  "$(jq -r '.operationId + " " + .sha256 + " " + .filename' <<<"$primera")"
ok "ticket nuevo" "$([ "$(jq -r .downloadUrl <<<"$RB")" != "$(jq -r .downloadUrl <<<"$primera")" ] && echo sí)" sí
ok "el ticket de la repetición descarga" "$(descargar "$(jq -r .downloadUrl <<<"$RB")" "$TMP/repetido")" 200
ok "y es el mismo archivo" "$(openssl dgst -sha256 -binary "$TMP/repetido" | base64)" "$(jq -r .sha256 <<<"$primera")"
ok "el ticket de la primera petición sigue valiendo una vez" "$(descargar "$(jq -r .downloadUrl <<<"$primera")" "$TMP/primero")" 200
exportar duena presupuesto '{"formato":"pdf"}' "$CLAVE_IDEM"
ok "misma clave y otro cuerpo: 409" "$RC" 409
echo "      $(jq -c '{codigo, mensaje}' <<<"$RB" 2>/dev/null)"
exportar duena presupuesto '{"formato":"xlsx"}' "no-es-uuid7"
ok "clave que no es UUIDv7: 400" "$RC" 400

echo "== Acceso ajeno y tickets [$SECONDS s]"
for r in "GET /proyectos/$PRY" "GET /presupuestos/$PR" "GET /presupuestos/$PR/cronograma" "GET /apus/${APUS[0]}" \
  "GET /documentos/presupuesto/$PR/preflight?formato=xlsx"; do
  api ajena "${r% *}" "${r#* }"
  ok "otra cuenta: ${r% *} ${r#* } da 404" "$RC" 404
  ok "otra cuenta: la respuesta no muestra datos del proyecto" "$(grep -cE "E2E k3d|CAPITULO E2E|E2E-APU|$PRY" <<<"$RB")" 0
done
exportar ajena presupuesto '{"formato":"xlsx"}' "$(uuid7)"
ok "otra cuenta: exportar el presupuesto ajeno da 404" "$RC" 404
exportar ajena presupuesto '{"formato":"xlsx"}' "$CLAVE_IDEM"
ok "otra cuenta con la clave de la dueña: 404, sin la operación ajena" "$RC $(grep -c "$(jq -r .operationId <<<"$primera")" <<<"$RB")" "404 0"
api ajena GET "/proyectos?size=200"
ok "otra cuenta: su lista no incluye el proyecto" "$(grep -c "$PRY" <<<"$RB")" 0
ok "sin token: exportar da 401" "$(curl -s -o /dev/null -w '%{http_code}' -H 'Content-Type: application/json' \
  -H "Idempotency-Key: $(uuid7)" --data '{"formato":"xlsx"}' "$B/documentos/presupuesto/$PR/exportaciones")" 401
ok "ticket inventado: 404" "$(descargar "/api/v1/documentos/descargas/$(openssl rand -base64 32 | tr '+/' '-_' | tr -d '=')" "$TMP/x")" 404
ok "ticket mal formado: 404" "$(descargar "/api/v1/documentos/descargas/..%2F..%2Fq%2Fhealth" "$TMP/x")" 404
# Ticket vencido: se adelanta su emisión 10 minutos en la base (vive 5).
exportar duena presupuesto '{"formato":"xlsx"}' "$CLAVE_IDEM"
url="$(jq -r .downloadUrl <<<"$RB")"
hash="$(printf '%s' "${url##*/}" | openssl dgst -sha256 -r | cut -d' ' -f1)"
ok "ticket vencido en la base" "$(sql "UPDATE documento_descarga_ticket SET issued_at = now() - interval '10 minutes', expires_at = now() - interval '5 minutes' WHERE token_sha256 = '$hash' RETURNING 'vencido'")" vencido
ok "ticket vencido: 404" "$(descargar "$url" "$TMP/x")" 404
# Objeto vencido: se adelanta la subida 25 horas (Core lo entrega 24).
exportar duena presupuesto '{"formato":"xlsx"}' "$CLAVE_IDEM"
url="$(jq -r .downloadUrl <<<"$RB")"
ok "objeto vencido en la base" "$(sql "UPDATE documento_exportacion SET uploaded_at = uploaded_at - interval '25 hours' WHERE operation_id = '$(jq -r .operationId <<<"$primera")' RETURNING 'vencido'")" vencido
ok "objeto vencido: el ticket emitido antes ya no descarga" "$(descargar "$url" "$TMP/x")" 404
exportar duena presupuesto '{"formato":"xlsx"}' "$CLAVE_IDEM"
ok "objeto vencido: repetir la clave da 409 exportacion-expirada" "$RC $(jq -r .codigo <<<"$RB")" "409 exportacion-expirada"
exportar duena presupuesto '{"formato":"xlsx"}' "$(uuid7)"
ok "objeto vencido: con otra clave se genera de nuevo" "$RC" 200

echo "== Limpieza [$SECONDS s]"
if [ -z "${SALIDA:-}" ]; then
  api duena DELETE "/proyectos/$PRY"
  ok "proyecto de prueba borrado" "$RC" 204
else
  echo "      SALIDA definida: se conservan el proyecto $PRY y los archivos en $OUT"
fi

echo
echo "Fallos: $FALLOS ($SECONDS s)"
[ "$FALLOS" -eq 0 ]
