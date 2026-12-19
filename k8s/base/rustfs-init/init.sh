#!/bin/sh
# Prepara RustFS. Cada orden deja el mismo resultado aunque se repita.
set -eu
bucket=propuestas-documentos
export RC_HOST_r="http://$ADMIN_ACCESS_KEY:$ADMIN_SECRET_KEY@rustfs:9000"

i=0
until rc ready r >/dev/null 2>&1; do
  i=$((i + 1))
  [ "$i" -lt 120 ] || { echo "RustFS no responde"; exit 1; }
  sleep 2
done

rc bucket create --ignore-existing "r/$bucket"
# `rule import` sustituye las reglas; `rule add` añadiría una más en cada ejecución.
rc bucket lifecycle rule import "r/$bucket" /init/vencimiento.json

cuenta() { # nombre de la política, usuario, clave
  rc admin policy create r "$1" "/init/politica-$1.json"
  rc admin user add r "$2" "$3"
  rc admin policy attach r "$1" --user "$2"
}
cuenta core "$CORE_ACCESS_KEY" "$CORE_SECRET_KEY"
cuenta documentos "$DOCUMENTOS_ACCESS_KEY" "$DOCUMENTOS_SECRET_KEY"
echo "RustFS preparado"
