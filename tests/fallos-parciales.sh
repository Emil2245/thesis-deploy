#!/usr/bin/env bash
# Fallos parciales: con Documentos y luego RustFS a 0 réplicas, Core sigue respondiendo (inicio de
# sesión y lista de proyectos), la exportación da un error claro y rápido (no 500 genérico ni cuelgue)
# y, al volver la réplica, se recupera sola sin reiniciar Core. Deja las réplicas como estaban.
# Interrumpe el clúster: correrlo solo, con el candado exclusivo si hay otras pruebas.
#   PUERTO=18080 tests/fallos-parciales.sh
set -uo pipefail
export PATH="$HOME/.local/bin:$PATH"
APP="${APP:-http://propuestas.localhost:${PUERTO:-8090}}"
B="$APP/api/v1"
K=(kubectl --context "${CONTEXTO:-k3d-propuestas}" -n "${NAMESPACE:-propuestas}")
FALLOS=0
TMP="$(mktemp -d)"
chmod 700 "$TMP"
reponer() {
  for d in documentos rustfs; do
    [ "$("${K[@]}" get deploy "$d" -o jsonpath='{.spec.replicas}')" = 1 ] || "${K[@]}" scale deploy "$d" --replicas=1 >/dev/null
  done
  rm -rf "$TMP"
}
trap reponer EXIT

ok() { # descripción, obtenido, esperado
  if [ "$2" = "$3" ]; then echo "OK    $1"; else echo "FALLA $1: esperado «$3», obtenido «$2»"; FALLOS=$((FALLOS + 1)); fi
}
uuid7() { python3 -I -c 'import os,time;b=bytearray(int(time.time()*1000).to_bytes(6,"big")+os.urandom(10));b[6]=b[6]&15|112;b[8]=b[8]&63|128;h=b.hex();print("-".join((h[:8],h[8:12],h[12:16],h[16:20],h[20:])))'; }
login() {
  CLAVE="$("${K[@]}" get secret core -o jsonpath='{.data.SEED_JOHN_PASSWORD}' | base64 -d)" \
    jq -n '{email: "john@uce.edu.ec", password: env.CLAVE}' |
    curl -s -m 20 -o "$TMP/login" -w '%{http_code}' -H 'Content-Type: application/json' --data @- "$B/auth/login"
}
api() { # método, ruta, [cuerpo], [cabecera] -> RC, RB, SEG (segundos)
  local t=$SECONDS
  RC="$(curl -s -m 60 -o "$TMP/rb" -w '%{http_code}' -K "$TMP/auth" -H 'Content-Type: application/json' \
    ${4:+-H "$4"} -X "$1" "$B$2" ${3:+--data "$3"})"
  RB="$(cat "$TMP/rb")"
  SEG=$((SECONDS - t))
}
exportar() { api POST "/documentos/presupuesto/$PR/exportaciones" '{"formato":"xlsx"}' "Idempotency-Key: $(uuid7)"; }
descargar() { curl -s -m 60 -o /dev/null -w '%{http_code}' "$APP$1"; }
core_json() { "${K[@]}" get pods -l app.kubernetes.io/name=core,'!prueba' -o json |
  jq '[.items[] | {name: .metadata.name, uid: .metadata.uid, hash: .metadata.labels["pod-template-hash"],
       restarts: ([.status.containerStatuses[]?.restartCount] | add // 0)}]'; }
# Los pods originales siguen vivos (mismo UID) sin reinicios. El HPA puede añadir réplicas (nuevas, sin
# reinicios y del mismo ReplicaSet) o quitar originales al bajar de escala: eso solo vale si el
# ReplicaSet registró «Deleted pod: <nombre>» (SuccessfulDelete); cualquier otra desaparición es caída.
core_estable() {
  core_json >"$TMP/ahora.json"
  "${K[@]}" get events --field-selector involvedObject.kind=ReplicaSet,reason=SuccessfulDelete -o json |
    jq '[.items[].message | capture("Deleted pod: (?<n>\\S+)").n]' >"$TMP/borrados.json"
  jq -nr --slurpfile antes "$TMP/antes.json" --slurpfile ahora "$TMP/ahora.json" --slurpfile borr "$TMP/borrados.json" '
    ($antes[0]) as $a | ($ahora[0]) as $h | ($borr[0]) as $b | ($a[0].hash) as $hash |
    [ ($a[] | . as $o | ($h | map(select(.uid == $o.uid)) | first) as $v |
        if $v == null then (if ($b | index($o.name)) then empty else "\($o.name) desapareció sin bajada de escala" end)
        elif $v.restarts != $o.restarts then "\($o.name) se reinició (\($o.restarts) → \($v.restarts))"
        else empty end),
      ($h[] | select(.hash != $hash) | "\(.name) es de otro ReplicaSet (\(.hash))"),
      ($h[] | . as $v | select(($a | map(.uid) | index($v.uid)) == null and $v.restarts > 0) | "\(.name) (nuevo) se reinició") ]
    | if length == 0 then "sí" else join("; ") end'
}

echo "== Datos y exportación de referencia [$SECONDS s]"
ok "inicio de sesión de John" "$(login)" 200
printf 'header = "Authorization: Bearer %s"\n' "$(jq -r .accessToken "$TMP/login")" >"$TMP/auth"
M="$(date +%s)"
api POST /proyectos "{\"nombreProyecto\":\"Fallos parciales $M\",\"anio\":2026,\"fechaInicio\":\"2026-01-05\",\"plazoEjecucion\":1,\"plazoUnidad\":\"MES\",\"direccionInstitucional\":\"UCE\"}"
PRY="$(jq -r .id <<<"$RB")"
api GET "/proyectos/$PRY/presupuestos"
PR="$(jq -r '.[0].presupuestoId' <<<"$RB")"
api POST "/proyectos/$PRY/insumos" '{"codigo":"FP-1","tipo":"MATERIAL","descripcion":"Material","unidad":"u","precioUnitario":"2.50"}'
INS="$(jq -r .id <<<"$RB")"
api POST "/presupuestos/$PR/apus" '{"codigo":"FP-APU","descripcion":"APU","unidad":"u"}'
APU="$(jq -r .id <<<"$RB")"
api POST "/apus/$APU/detalles" "{\"seccionTipo\":\"MATERIAL\",\"insumoId\":\"$INS\",\"cantidad\":\"2.000000\"}"
api POST "/presupuestos/$PR/capitulos" '{"descripcion":"CAP"}'
CAP="$(jq -r '.capitulos[0].id' <<<"$RB")"
api POST "/presupuestos/$PR/capitulos/$CAP/rubros" "{\"apuId\":\"$APU\",\"cantidad\":\"3.000000\"}"
ok "rubro creado" "$RC" 201
api POST "/presupuestos/$PR/cronograma" '{"unidadTiempo":"SEMANA","numeroPeriodos":1}'
api PATCH "/cronogramas/$(jq -r .id <<<"$RB")/actividades/$(jq -r '.actividades[0].id' <<<"$RB")" '{"operacion":"DISTRIBUIR_UNIFORME","periodos":[1]}'
ok "cronograma completo" "$(jq -r .estadoDistribucion <<<"$RB")" COMPLETO
exportar
ok "exportación de referencia" "$RC" 200
core_json >"$TMP/antes.json"
echo "      Core: $(jq -r 'map("\(.name):\(.restarts)") | join(" ")' "$TMP/antes.json")"

caida() { # deployment
  local d="$1" ticket
  echo "== $d a 0 réplicas [$SECONDS s]"
  exportar
  ticket="$(jq -r '.downloadUrl // empty' <<<"$RB")"
  "${K[@]}" scale deploy "$d" --replicas=0 >/dev/null
  "${K[@]}" wait --for=delete pod -l "app.kubernetes.io/name=$d" --timeout=90s >/dev/null 2>&1
  ok "$d sin pods" "$("${K[@]}" get pods -l "app.kubernetes.io/name=$d" -o name | wc -l)" 0
  ok "Core: inicio de sesión" "$(login)" 200
  api GET "/proyectos?size=5"
  ok "Core: lista de proyectos" "$RC" 200
  exportar
  echo "      exportación: $RC en $SEG s, $(jq -c '{codigo, mensaje}' <<<"$RB" 2>/dev/null || echo "$RB" | head -c 200)"
  ok "exportación: error 5xx distinto de 500 y con código" "$([ "$RC" -ge 501 ] && [ "$RC" -le 504 ] && [ -n "$(jq -r '.codigo // empty' <<<"$RB")" ] && echo sí)" sí
  ok "exportación: responde en menos de 30 s" "$([ "$SEG" -lt 30 ] && echo sí)" sí
  if [ "$d" = rustfs ]; then
    local t=$SECONDS c
    c="$(descargar "$ticket")"
    echo "      descarga de un ticket emitido antes: $c en $((SECONDS - t)) s"
    ok "descarga sin almacenamiento: 5xx distinto de 500, sin cuelgue" "$([ "$c" -ge 501 ] && [ "$c" -le 504 ] && [ $((SECONDS - t)) -lt 30 ] && echo sí)" sí
  fi
  "${K[@]}" scale deploy "$d" --replicas=1 >/dev/null
  "${K[@]}" rollout status deploy "$d" --timeout=180s >/dev/null
  local t=$SECONDS
  for _ in $(seq 30); do
    exportar
    [ "$RC" = 200 ] && break
    sleep 2
  done
  ok "se recupera sola: exportación 200 ($((SECONDS - t)) s tras estar lista)" "$RC" 200
  ok "y el archivo se descarga" "$(descargar "$(jq -r .downloadUrl <<<"$RB")")" 200
  ok "Core: pods originales vivos y sin reinicios (el HPA puede escalar)" "$(core_estable)" sí
  echo "      Core ahora: $(jq -r 'map("\(.name):\(.restarts)") | join(" ")' "$TMP/ahora.json")"
}
caida documentos
caida rustfs

echo "== Limpieza [$SECONDS s]"
api DELETE "/proyectos/$PRY"
ok "proyecto de prueba borrado" "$RC" 204
echo
echo "Fallos: $FALLOS ($SECONDS s)"
[ "$FALLOS" -eq 0 ]
