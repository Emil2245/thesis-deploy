#!/bin/bash
# Genera las claves de Compose dentro de un contenedor (no usa bash ni openssl del equipo) y las
# deja en el volumen «claves», un directorio por consumidor. Nada va a git ni a la salida.
# Si ya existen, no cambia nada: borrarlas dejaría la base con otra contraseña.
set -euo pipefail
umask 027
D="${CLAVES_DIR:?}"
cd "$D"
if [ -f .listas ]; then
  echo "Las claves ya existen; no se tocan."
  exit 0
fi
# Un intento anterior a medias: se empieza de nuevo (la base aún no se creó con ellas).
rm -rf postgres rustfs rustfs-init core documentos
mkdir postgres rustfs rustfs-init core documentos

clave() { openssl rand -hex 20; }
# Las cuentas sembradas exigen 8 caracteres con letra y número.
clave_usuario() { echo "a1$(openssl rand -hex 10)"; }
BD="$(clave)" ADMIN="$(clave)" S3_CORE="$(clave)" S3_DOCUMENTOS="$(clave)"

openssl genpkey -quiet -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out core/privateKey.pem
openssl pkey -in core/privateKey.pem -pubout -out core/publicKey.pem
openssl genpkey -quiet -algorithm RSA -pkeyopt rsa_keygen_bits:2048 -out core/service-privateKey.pem
openssl pkey -in core/service-privateKey.pem -pubout -out documentos/service-publicKey.pem

printf 'POSTGRESQL_PASSWORD=%s\n' "$BD" >postgres/env
printf 'propuestas-admin' >rustfs/access_key
printf '%s' "$ADMIN" >rustfs/secret_key
cat >rustfs-init/env <<FIN
ADMIN_ACCESS_KEY=propuestas-admin
ADMIN_SECRET_KEY=$ADMIN
CORE_ACCESS_KEY=core
CORE_SECRET_KEY=$S3_CORE
DOCUMENTOS_ACCESS_KEY=documentos
DOCUMENTOS_SECRET_KEY=$S3_DOCUMENTOS
FIN
cat >core/env <<FIN
DB_PASSWORD=$BD
AWS_ACCESS_KEY_ID=core
AWS_SECRET_ACCESS_KEY=$S3_CORE
SEED_ADMIN_PASSWORD=$(clave_usuario)
SEED_JOHN_PASSWORD=$(clave_usuario)
SEED_ANA_PASSWORD=$(clave_usuario)
FIN
cat >documentos/env <<FIN
AWS_ACCESS_KEY_ID=documentos
AWS_SECRET_ACCESS_KEY=$S3_DOCUMENTOS
FIN
# Lectura para el dueño y el grupo 0: RustFS corre con su propio usuario y el grupo 0.
chmod 0440 ./*/*
chmod 0750 ./*/
touch .listas
echo "Claves generadas."
