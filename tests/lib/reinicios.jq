# Reinicios de cada pod, separando los que explica un arranque del nodo (apagado de la laptop o
# del contenedor de k3d) de los que son fallos de la aplicación.
# Entrada: lista de pods (kubectl get pods -o json | .items). $arranques: {nodo: epoch en que
# arrancó su kubelet}. Salida, una línea por pod: «nombre sin_explicar explicados».
#
# Un reinicio lo explica el arranque del nodo solo si se cumple todo:
#   - es el único reinicio del contenedor (restartCount 1): de los anteriores no queda rastro;
#   - lastState.terminated.reason es Unknown o Completed (lo que deja k3s al volver: Unknown con
#     exitCode 255); OOMKilled, Error o una sonda fallida dan otra razón;
#   - el contenedor anterior arrancó antes que el kubelet actual del nodo;
#   - el actual está corriendo y arrancó después.
# Sin hora de arranque del nodo no se explica nada: cuenta como fallo.
def segundos: sub("\\.[0-9]+Z$"; "Z") | fromdate;
def explicado($s):
  $s != null and .restartCount == 1
  and ((.lastState.terminated.reason // "") | IN("Unknown", "Completed"))
  and (.lastState.terminated.startedAt // null) != null
  and (.lastState.terminated.startedAt | segundos) < $s
  and (.state.running.startedAt // null) != null
  and (.state.running.startedAt | segundos) >= $s;
.[] | $arranques[.spec.nodeName // ""] as $s
| [.status.containerStatuses[]?, .status.initContainerStatuses[]? | select(.restartCount > 0)] as $r
| "\(.metadata.name) \([$r[] | select(explicado($s) | not) | .restartCount] | add // 0) \([$r[] | select(explicado($s))] | length)"
