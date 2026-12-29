// Carga contra la aplicación en k3d (scripts/local-up.sh), solo por la dirección pública.
// Cuenta: john@uce.edu.ec, de prueba; su clave llega en la variable CLAVE_CARGA (la pone
// tests/lib/carga.sh). El setup crea un proyecto exportable (insumos, APUs con
// especificación, capítulos, rubros y cronograma completo), como tests/e2e-export.sh, y el teardown
// lo borra. Cualquier código distinto del esperado es un fallo: también un 409 o un 5xx.
import http from 'k6/http';
import { check, fail, sleep } from 'k6';
import { Counter } from 'k6/metrics';

export const BASE = __ENV.APP || 'http://propuestas.localhost:8090';
export const API = `${BASE}/api/v1`;
// Proyecto de ejemplo del Centro Médico Tulcán: 298 APUs, exportable. Es la lectura y la exportación pesadas.
// John trabaja sobre una copia, que se borra al terminar; sin ejemplos se usa solo el proyecto creado.
const EJEMPLO_GRANDE = __ENV.EJEMPLO_GRANDE || '0192f6c4-7c8a-7abc-8001-010000000001';
const EMAIL = __ENV.EMAIL_CARGA || 'john@uce.edu.ec';
const PROB_EXPORTAR = Number(__ENV.PROB_EXPORTAR || 0.1);
const NUM_APUS = Number(__ENV.NUM_APUS || 6);
// Lecturas extra del presupuesto grande por iteración: dan más CPU de Core por usuario
// (tests/run-hpa.sh usa 2 para que el HPA escale también con la JVM caliente).
const LECTURAS_GRANDES = Number(__ENV.LECTURAS_GRANDES || 0);

export const fallos = new Counter('fallos');
const JSON_H = { 'Content-Type': 'application/json' };

// Formatos del proyecto creado (los 8 de tests/e2e-export.sh).
export const FORMATOS = [
  ['presupuesto', { formato: 'xlsx' }],
  ['presupuesto', { formato: 'pdf', orientacion: 'vertical' }],
  ['apus', { formato: 'xlsx', layout: 'pestanas' }],
  ['apus', { formato: 'pdf' }],
  ['especificaciones-tecnicas', { formato: 'docx', titulo1: 'ESPECIFICACIONES TECNICAS', titulo2: 'Carga k3d' }],
  ['cronograma', { formato: 'xlsx' }],
  ['cronograma', { formato: 'pdf', papel: 'a4' }],
  ['cronograma', { formato: 'mspdi' }],
];

// Exige el código esperado; si no, lo cuenta y deja una línea con la hora para ubicarlo en la
// línea de tiempo (tests/run-hpa.sh agrupa estas líneas por evento).
export function esperar(r, codigo, nombre) {
  const bien = r.status === codigo;
  check(r, { [`${nombre} ${codigo}`]: () => bien });
  if (!bien) {
    fallos.add(1, { nombre, status: String(r.status) });
    console.warn(`FALLO ${new Date().toISOString()} ${nombre} ${r.status} ${r.error_code || ''}`);
  }
  return bien;
}

function api(metodo, ruta, cuerpo, token, nombre, extra = {}) {
  const params = { headers: { ...JSON_H, Authorization: `Bearer ${token}`, ...extra }, tags: { name: nombre } };
  return http.request(metodo, `${API}${ruta}`, cuerpo === null ? null : JSON.stringify(cuerpo), params);
}

export function login() {
  const clave = __ENV.CLAVE_CARGA;
  if (!clave) fail('falta CLAVE_CARGA');
  const r = http.post(`${API}/auth/login`, JSON.stringify({ email: EMAIL, password: clave }),
    { headers: JSON_H, tags: { name: 'login' } });
  if (!esperar(r, 200, 'login')) return null;
  return r.json('accessToken');
}

// Idempotency-Key en UUIDv7 (contrato §8): 48 bits de milisegundos, versión 7 y variante RFC 4122.
export function uuidv7() {
  const h = Date.now().toString(16).padStart(12, '0');
  const r = (n) => Array.from({ length: n }, () => Math.floor(Math.random() * 16).toString(16)).join('');
  const variante = (8 + Math.floor(Math.random() * 4)).toString(16);
  return `${h.slice(0, 8)}-${h.slice(8, 12)}-7${r(3)}-${variante}${r(3)}-${r(12)}`;
}

// Paso de preparación: si falla, se aborta la prueba (no tiene sentido medir sin datos).
function paso(r, codigo, que) {
  if (r.status !== codigo) fail(`setup: ${que} dio ${r.status}`);
  return r.json();
}

// Copia el ejemplo grande. Devuelve su proyecto y su presupuesto vigente, o null si no está cargado.
export function copiarGrande(t) {
  const r = api('POST', `/proyectos-ejemplo/${EJEMPLO_GRANDE}/copias`, { nombre: `Carga grande ${Date.now()}` }, t, 'setup');
  if (r.status === 404) return null;
  const pry = paso(r, 201, 'copia del ejemplo').proyecto.id;
  const pr = paso(api('GET', `/proyectos/${pry}/presupuestos`, null, t, 'setup'), 200, 'presupuestos de la copia')
    .filter((p) => p.esVigente)[0].presupuestoId;
  return { pry, pr };
}

export function prepararProyecto() {
  const t = login();
  if (!t) fail('setup: inicio de sesión fallido');
  const marca = `${Date.now()}`;
  const pry = paso(api('POST', '/proyectos', { nombreProyecto: `Carga k3d ${marca}`, anio: 2026,
    fechaInicio: '2026-01-05', plazoEjecucion: 3, plazoUnidad: 'MES', direccionInstitucional: 'UCE' },
  t, 'setup'), 201, 'proyecto').id;
  const pr = paso(api('GET', `/proyectos/${pry}/presupuestos`, null, t, 'setup'), 200, 'presupuestos')
    .filter((p) => p.esVigente)[0].presupuestoId;
  paso(api('PUT', `/proyectos/${pry}/ci`, { porcentajeIndirecto: 0.18, ciIndividualHabilitado: false }, t, 'setup'), 200, 'CI');
  const ins = {};
  for (const [tipo, precio] of [['MATERIAL', '5.25'], ['MANO_OBRA', '4.13'], ['EQUIPO', '12.50'], ['TRANSPORTE', '0.35']]) {
    ins[tipo] = paso(api('POST', `/proyectos/${pry}/insumos`, { codigo: `CARGA-${tipo}`, tipo,
      descripcion: `Insumo ${tipo}`, unidad: 'u', precioUnitario: precio }, t, 'setup'), 201, `insumo ${tipo}`).id;
  }
  const filas = [['MATERIAL', '1.250000'], ['MANO_OBRA', '2.000000', '0.350000'], ['EQUIPO', '1.000000', '0.350000'], ['TRANSPORTE', '3.000000']];
  const caps = [];
  for (let c = 1; c <= 2; c += 1) {
    const r = paso(api('POST', `/presupuestos/${pr}/capitulos`, { descripcion: `CAPITULO CARGA ${c}` }, t, 'setup'), 201, 'capítulo');
    caps.push(r.capitulos[c - 1].id);
  }
  const apus = [];
  for (let n = 1; n <= NUM_APUS; n += 1) {
    const apu = paso(api('POST', `/presupuestos/${pr}/apus`, { codigo: `CARGA-APU-${n}`,
      descripcion: `APU ${n} de carga`, unidad: 'm2' }, t, 'setup'), 201, 'APU').id;
    for (const [sec, cant, rend] of filas) {
      paso(api('POST', `/apus/${apu}/detalles`, { seccionTipo: sec, insumoId: ins[sec], cantidad: cant,
        ...(rend ? { rendimiento: rend } : {}) }, t, 'setup'), 201, 'fila');
    }
    paso(api('PUT', `/apus/${apu}/especificacion-tecnica`, { texto: `Especificación del APU ${n}.` }, t, 'setup'), 200, 'especificación');
    paso(api('POST', `/presupuestos/${pr}/capitulos/${caps[n % 2]}/rubros`, { apuId: apu,
      cantidad: `${(10 + n).toFixed(6)}` }, t, 'setup'), 201, 'rubro');
    apus.push(apu);
  }
  const cr = paso(api('POST', `/presupuestos/${pr}/cronograma`, { unidadTiempo: 'SEMANA', numeroPeriodos: 4 }, t, 'setup'), 201, 'cronograma');
  let ultimo = null;
  cr.actividades.forEach((a, i) => {
    ultimo = paso(api('PATCH', `/cronogramas/${cr.id}/actividades/${a.id}`, { operacion: 'DISTRIBUIR_UNIFORME',
      periodos: i % 2 ? [2, 3, 4] : [1, 2, 3] }, t, 'setup'), 200, 'actividad');
  });
  if (!ultimo || ultimo.estadoDistribucion !== 'COMPLETO') fail('setup: cronograma incompleto');
  if (!paso(api('GET', `/presupuestos/${pr}/validacion`, null, t, 'setup'), 200, 'validación').exportable) fail('setup: presupuesto no exportable');
  const grande = copiarGrande(t);
  // Marca para los scripts: aquí empieza la carga medida.
  console.log(`SETUP-FIN ${new Date().toISOString()} apus=${apus.length} grande=${grande !== null}`);
  return { pry, pr, apus, grande };
}

export function borrarProyecto(d) {
  const t = login();
  if (!t) return;
  if (d.pry) api('DELETE', `/proyectos/${d.pry}`, null, t, 'teardown');
  if (d.grande) api('DELETE', `/proyectos/${d.grande.pry}`, null, t, 'teardown');
}

// POST de exportación con clave nueva y descarga por el ticket de un solo uso.
export function exportar(token, presupuesto, doc, cuerpo, nombre = 'exportar') {
  const r = api('POST', `/documentos/${doc}/${presupuesto}/exportaciones`, cuerpo, token, nombre, { 'Idempotency-Key': uuidv7() });
  if (!esperar(r, 200, nombre)) return false;
  const d = http.get(`${BASE}${r.json('downloadUrl')}`, { tags: { name: 'descarga' } });
  return esperar(d, 200, 'descarga');
}

// Un usuario: inicia sesión una vez (por VU) y luego lista proyectos, lee un presupuesto con sus
// APUs y uno de ellos, y a veces exporta. Entre iteraciones, 1–3 s de pausa.
let token = null;
export function iteracion(d) {
  if (!token) {
    token = login();
    if (!token) { sleep(1); return; }
  }
  esperar(http.get(`${BASE}/`, { tags: { name: 'web' } }), 200, 'web');
  esperar(api('GET', '/proyectos?page=0&size=25', null, token, 'proyectos'), 200, 'proyectos');
  const pr = d.grande && Math.random() < 0.5 ? d.grande.pr : d.pr;
  esperar(api('GET', `/presupuestos/${pr}`, null, token, 'presupuesto'), 200, 'presupuesto');
  const lista = api('GET', `/presupuestos/${pr}/apus?page=0&size=25`, null, token, 'apus');
  if (esperar(lista, 200, 'apus')) {
    const items = lista.json('items') || [];
    if (items.length) esperar(api('GET', `/apus/${items[Math.floor(Math.random() * items.length)].id}`, null, token, 'apu'), 200, 'apu');
  }
  for (let i = 0; d.grande && i < LECTURAS_GRANDES; i += 1) {
    esperar(api('GET', `/presupuestos/${d.grande.pr}`, null, token, 'presupuesto grande'), 200, 'presupuesto grande');
  }
  if (Math.random() < PROB_EXPORTAR) {
    const [doc, cuerpo] = FORMATOS[Math.floor(Math.random() * FORMATOS.length)];
    exportar(token, d.pr, doc, cuerpo);
  }
  sleep(1 + Math.random() * 2);
}

// Umbrales = metas de E5. Solo cuentan las peticiones del escenario, no las del setup.
export function umbrales(escenario) {
  return {
    [`http_req_failed{scenario:${escenario}}`]: ['rate<0.01'],
    [`http_req_duration{scenario:${escenario}}`]: ['p(95)<2000'],
    [`checks{scenario:${escenario}}`]: ['rate>0.99'],
  };
}
