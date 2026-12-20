#!/usr/bin/env bash
# Línea de tiempo de E5, cada 10 s hasta que lo detengan: réplicas de Core (deseadas por el HPA,
# del Deployment y listas), CPU según el HPA, réplicas de Core en UP según Prometheus, réplicas
# listas de Documentos y web, y memoria máxima de sus pods (kubectl top, MiB).
#   tests/record-timeline.sh salida.csv http://127.0.0.1:<puerto de Prometheus>
set -u
K=(kubectl --context "${CONTEXTO:-k3d-propuestas}" -n "${NAMESPACE:-propuestas}" --request-timeout=8s)
out="$1" prom="$2"
inicio=$SECONDS
echo "hora,t_s,cpu_hpa_pct,deseadas_hpa,replicas_core,listas_core,up_core_prometheus,listas_documentos,listas_web,mem_core_max_mib,mem_documentos_max_mib,mem_web_max_mib" >"$out"
while :; do
  hora="$(date -u +%Y-%m-%dT%H:%M:%SZ)"
  hpa="$("${K[@]}" get hpa core -o json 2>/dev/null | jq -r '"\(.status.currentMetrics[0].resource.current.averageUtilization // ""),\(.status.desiredReplicas // "")"')"
  dep="$("${K[@]}" get deploy core documentos web -o json 2>/dev/null | jq -r '[.items[] | {(.metadata.name): .}] | add
    | "\(.core.spec.replicas // ""),\(.core.status.readyReplicas // 0),\(.documentos.status.readyReplicas // 0),\(.web.status.readyReplicas // 0)"')"
  IFS=, read -r rep_core listas_core listas_doc listas_web <<<"${dep:-,,,}"
  up="$(curl -s --max-time 5 "$prom/api/v1/query" --data-urlencode 'query=count(up{job="core"} == 1)' | jq -r '.data.result[0].value[1] // 0' 2>/dev/null)"
  mem="$("${K[@]}" top pods --no-headers 2>/dev/null | awk '
    {n=$1; sub(/-[a-z0-9]+-[a-z0-9]+$/, "", n); m=$3; sub(/Mi$/, "", m); if (m + 0 > max[n]) max[n] = m + 0}
    END {printf "%s,%s,%s", max["core"], max["documentos"], max["web"]}')"
  echo "$hora,$((SECONDS - inicio)),${hpa:-,},$rep_core,$listas_core,${up:-},$listas_doc,$listas_web,${mem:-,,}" >>"$out"
  sleep 10
done
