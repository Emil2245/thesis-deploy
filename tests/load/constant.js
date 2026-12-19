// Carga constante (VUS usuarios durante DURACION) para provocar caídas y actualizaciones mientras
// dura: tests/resiliencia.sh.
import { prepararProyecto, borrarProyecto, iteracion, umbrales } from './common.js';

export const options = {
  scenarios: {
    carga: {
      executor: 'constant-vus',
      vus: Number(__ENV.VUS || 20),
      duration: __ENV.DURACION || '5m',
      gracefulStop: '30s',
    },
  },
  thresholds: umbrales('carga'),
  summaryTrendStats: ['avg', 'min', 'med', 'p(90)', 'p(95)', 'p(99)', 'max'],
  setupTimeout: '3m',
};
export function setup() { return prepararProyecto(); }
export default function (d) { iteracion(d); }
export function teardown(d) { borrarProyecto(d); }
