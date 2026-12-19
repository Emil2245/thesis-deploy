#!/usr/bin/env bash
# Seguridad del clúster k3d encendido: Trivy (HIGH y CRITICAL) sobre las imágenes de Core,
# Documentos y web que corren; el namespace frente a Pod Security «restricted» (en seco, sin cambiar
# nada); y runAsNonRoot y usuario de cada pod. Los manifiestos se revisan con scripts/validate.sh.
# Falla si alguna imagen tiene hallazgos CRITICAL o si algún pod viola «restricted». Los HIGH se informan.
#   OUT=/ruta tests/security-scans.sh   dónde dejar los resultados (por omisión tests/security/results/,
#   ignorado por git; para renovar la evidencia: OUT=docs/evidencias/k3d-microservicios/seguridad)
set -u
export PATH="$HOME/.local/bin:$PATH"
cd "$(dirname "$0")/.." || exit 1
K=(kubectl --context k3d-propuestas -n propuestas)
out="${OUT:-tests/security/results}"
fallos=0
mkdir -p "$out"
for d in core documentos web; do
  img="$("${K[@]}" get deploy "$d" -o jsonpath='{.spec.template.spec.containers[0].image}')"
  trivy image --quiet --severity HIGH,CRITICAL "$img" >"$out/trivy-imagen-$d.txt" 2>&1
  echo "$d ($img): $(grep -h '^Total:' "$out/trivy-imagen-$d.txt" | paste -sd' ' | grep . || echo 'Total: 0')"
  if grep -qE 'CRITICAL: [1-9]' "$out/trivy-imagen-$d.txt"; then
    echo "FALLA: $d tiene hallazgos CRITICAL"; fallos=$((fallos + 1))
  fi
done
kubectl --context k3d-propuestas label --dry-run=server --overwrite ns propuestas \
  pod-security.kubernetes.io/enforce=restricted >"$out/pss.txt" 2>&1
if grep -qi 'warning' "$out/pss.txt"; then
  echo "FALLA: hay pods que violan Pod Security «restricted»:"; cat "$out/pss.txt"; fallos=$((fallos + 1))
else
  echo "OK: ningún pod viola Pod Security «restricted» (el namespace no se cambia: prueba en seco)"
fi
{
  echo "# pod  runAsNonRoot(pod)  runAsUser(pod)  runAsNonRoot(contenedores)"
  "${K[@]}" get pods -o jsonpath='{range .items[*]}{.metadata.name}{"  "}{.spec.securityContext.runAsNonRoot}{"  "}{.spec.securityContext.runAsUser}{"  "}{.spec.containers[*].securityContext.runAsNonRoot}{"\n"}{end}'
} >"$out/runasnonroot.txt"
echo "Resultados en $out"
echo "Fallos: $fallos (CRITICAL o Pod Security; los HIGH solo se informan)"
[ "$fallos" -eq 0 ]
