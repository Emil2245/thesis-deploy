# Clave de John y Ana. Es pública: docs/04-SEED-ESCENARIOS.md §1 del backend. Se carga con «source».
# Si alguien la cambió: CLAVE_PRUEBA=... al ejecutar la prueba. No existen si se desplegó con CUENTAS_PRUEBA=no.
# shellcheck shell=bash
export CLAVE_PRUEBA="${CLAVE_PRUEBA:-User123123}"
