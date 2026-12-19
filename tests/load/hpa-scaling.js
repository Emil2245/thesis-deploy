// Perfil de referencia de E5: sube de 0 a VUS usuarios en SUBIDA, mantiene MANTENER y baja en
// BAJADA (por omisión 20 usuarios, 1 min, 3 min y 1 min). Lo lanza tests/run-hpa.sh.
import { prepararProyecto, borrarProyecto, iteracion, umbrales } from './common.js';

const VUS = Number(__ENV.VUS || 20);
export const options = {
  scenarios: {
    carga: {
      executor: 'ramping-vus',
      startVUs: 0,
      stages: [
        { duration: __ENV.SUBIDA || '1m', target: VUS },
        { duration: __ENV.MANTENER || '3m', target: VUS },
        { duration: __ENV.BAJADA || '1m', target: 0 },
      ],
      gracefulRampDown: '30s',
    },
  },
  thresholds: umbrales('carga'),
  summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
  setupTimeout: '3m',
};
export function setup() { return prepararProyecto(); }
export default function (d) { iteracion(d); }
export function teardown(d) { borrarProyecto(d); }
