// N exportaciones a la vez, de los formatos más pesados del presupuesto sembrado grande (298
// APUs): APUs en PDF y en XLSX por pestañas, alternados. Cada una con clave nueva y su descarga.
// Lo lanza tests/exportaciones.sh. El setup no crea proyecto: solo inicia sesión.
import { exportar, login, PRESUPUESTO_GRANDE, umbrales } from './common.js';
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
  return { token };
}
export default function (d) {
  const [doc, cuerpo] = PESADOS[(__VU + __ITER) % PESADOS.length];
  exportar(d.token, PRESUPUESTO_GRANDE, doc, cuerpo, `exportar ${doc} ${cuerpo.formato}`);
}
