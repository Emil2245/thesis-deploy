// N exportaciones a la vez, de los formatos más pesados del proyecto de ejemplo grande (298
// APUs): APUs en PDF y en XLSX por pestañas, alternados. Cada una con clave nueva y su descarga.
// Lo lanza tests/exportaciones.sh. El setup copia el ejemplo y el teardown lo borra.
import { borrarProyecto, copiarGrande, exportar, login, umbrales } from './common.js';
import { fail } from 'k6';

const N = Number(__ENV.SIMULTANEAS || 5);
const PESADOS = [
  ['apus', { formato: 'pdf' }],
  ['apus', { formato: 'xlsx', layout: 'pestanas' }],
];
export const options = {
  scenarios: {
    carga: { executor: 'per-vu-iterations', vus: N, iterations: Number(__ENV.RONDAS || 3), maxDuration: '5m' },
  },
  thresholds: umbrales('carga'),
  summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
};
export function setup() {
  const token = login();
  if (!token) fail('setup: inicio de sesión fallido');
  const grande = copiarGrande(token);
  if (!grande) fail('setup: faltan los proyectos de ejemplo (scripts/datos.sh k3d ejemplos)');
  return { token, grande };
}
export function teardown(d) { borrarProyecto(d); }
export default function (d) {
  const [doc, cuerpo] = PESADOS[(__VU + __ITER) % PESADOS.length];
  exportar(d.token, d.grande.pr, doc, cuerpo, `exportar ${doc} ${cuerpo.formato}`);
}
