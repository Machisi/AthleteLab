const enc = new TextEncoder();
const dec = new TextDecoder();

const DEFAULT_PROXY_BASE_URL = 'https://athlete-lab-marc.grittylion20.chatgpt.site';
const MAX_BODY_BYTES = 65536;
const UPSTREAM_TIMEOUT_MS = 20000;
const STRAVA_MAX_PAGES = 5;
const STRAVA_PAGE_SIZE = 100;

const STRAVA_SPORT_MAP = {
  Run: 'Carrera',
  TrailRun: 'Carrera',
  VirtualRun: 'Carrera',
  Ride: 'Ciclismo',
  VirtualRide: 'Ciclismo',
  Swim: 'Natación',
  WeightTraining: 'Fuerza',
};

// ---------------------------------------------------------------------------
// Encoding, crypto & response helpers
// ---------------------------------------------------------------------------

/** Chunked base64 encoder to avoid call-stack overflow on large buffers. */
export function b64(data) {
  const bytes = new Uint8Array(data);
  const chunkSize = 0x8000;
  let binary = '';
  for (let i = 0; i < bytes.length; i += chunkSize) {
    binary += String.fromCharCode(...bytes.subarray(i, i + chunkSize));
  }
  return btoa(binary);
}

function unb64(value) {
  return Uint8Array.from(atob(value), (c) => c.charCodeAt(0));
}

function randomToken() {
  return b64(crypto.getRandomValues(new Uint8Array(32)))
    .replaceAll('+', '-')
    .replaceAll('/', '_')
    .replaceAll('=', '');
}

async function sha256Hex(value) {
  const digest = await crypto.subtle.digest('SHA-256', enc.encode(value));
  return Array.from(new Uint8Array(digest), (b) => b.toString(16).padStart(2, '0')).join('');
}

function jsonResponse(value, status = 200) {
  return Response.json(value, {
    status,
    headers: {
      'Cache-Control': 'private, no-store',
      'X-Content-Type-Options': 'nosniff',
    },
  });
}

class Failure extends Error {
  constructor(status, message) {
    super(message);
    this.status = status;
  }
}

function need(condition, status, message) {
  if (!condition) {
    throw new Failure(status, message);
  }
}

function proxyUrl(env, path) {
  const base = (env.PROXY_BASE_URL || DEFAULT_PROXY_BASE_URL).replace(/\/+$/, '');
  return base + path;
}

function validateCalendarDate(value) {
  need(
    typeof value === 'string' &&
      /^\d{4}-\d{2}-\d{2}$/.test(value) &&
      !Number.isNaN(Date.parse(value)) &&
      new Date(value).toISOString().slice(0, 10) === value,
    400,
    'Fecha inválida.',
  );
}

async function readJsonBody(request) {
  need(Number(request.headers.get('content-length') || 0) <= MAX_BODY_BYTES, 413, 'Petición demasiado grande.');
  const text = await request.text();
  need(text.length <= MAX_BODY_BYTES, 413, 'Petición demasiado grande.');
  let data;
  try {
    data = JSON.parse(text);
  } catch {
    throw new Failure(400, 'Petición inválida.');
  }
  need(data && typeof data === 'object' && !Array.isArray(data), 400, 'Petición inválida.');
  return data;
}

async function seal(env, scope, value) {
  const iv = crypto.getRandomValues(new Uint8Array(12));
  const key = await crypto.subtle.importKey('raw', unb64(env.ENCRYPTION_KEY), 'AES-GCM', false, ['encrypt']);
  const ciphertext = await crypto.subtle.encrypt(
    { name: 'AES-GCM', iv, additionalData: enc.encode(scope) },
    key,
    enc.encode(JSON.stringify(value)),
  );
  return `${b64(iv)}.${b64(ciphertext)}`;
}

async function open(env, scope, value) {
  const [iv, data] = value.split('.');
  const key = await crypto.subtle.importKey('raw', unb64(env.ENCRYPTION_KEY), 'AES-GCM', false, ['decrypt']);
  const plaintext = await crypto.subtle.decrypt(
    { name: 'AES-GCM', iv: unb64(iv), additionalData: enc.encode(scope) },
    key,
    unb64(data),
  );
  return JSON.parse(dec.decode(plaintext));
}

// ---------------------------------------------------------------------------
// Database helpers
// ---------------------------------------------------------------------------

async function putSecret(env, owner, name, value) {
  const sealed = await seal(env, `${owner}:${name}`, value);
  await env.DB.prepare(
    'INSERT INTO native_secrets(owner, name, value) VALUES(?, ?, ?) ON CONFLICT(owner, name) DO UPDATE SET value = excluded.value',
  )
    .bind(owner, name, sealed)
    .run();
}

async function getSecret(env, owner, name) {
  const row = await env.DB.prepare('SELECT value FROM native_secrets WHERE owner = ? AND name = ?')
    .bind(owner, name)
    .first();
  return row ? open(env, `${owner}:${name}`, row.value) : null;
}

async function checkRateLimit(env, key, max, seconds, now) {
  const window = Math.floor(now / seconds);
  const id = `${key}:${window}`;
  const row = await env.DB.prepare(
    'INSERT INTO native_limits(id, count, expires) VALUES(?, 1, ?) ON CONFLICT(id) DO UPDATE SET count = count + 1 RETURNING count',
  )
    .bind(id, (window + 2) * seconds)
    .first();
  need(row.count <= max, 429, 'Demasiados intentos. Inténtalo más tarde.');
}

async function authenticate(env, request, now) {
  const header = request.headers.get('authorization') || '';
  need(header.startsWith('Bearer '), 401, 'Vuelve a conectar el servicio.');
  const digest = await sha256Hex(header.slice(7));
  const row = await env.DB.prepare('SELECT owner FROM native_sessions WHERE digest = ? AND expires > ?')
    .bind(digest, now)
    .first();
  need(row, 401, 'La conexión ha caducado.');
  return row.owner;
}

async function createPending(env, owner, provider, identifier, value, now) {
  await env.DB.prepare('DELETE FROM native_pending WHERE expires < ?').bind(now).run();
  await env.DB.prepare('INSERT INTO native_pending(id, owner, provider, value, expires) VALUES(?, ?, ?, ?, ?)')
    .bind(await sha256Hex(identifier), owner, provider, await seal(env, `${owner}:pending`, value), now + 600)
    .run();
}

async function claimPending(env, provider, identifier, now) {
  const id = await sha256Hex(identifier);
  const claimed = `${provider}:claimed`;
  const row = await env.DB.prepare(
    'UPDATE native_pending SET provider = ? WHERE id = ? AND provider = ? AND expires > ? RETURNING owner, value',
  )
    .bind(claimed, id, provider, now)
    .first();
  need(row, 400, 'Autorización caducada o ya utilizada.');
  return {
    id,
    claimed,
    owner: row.owner,
    value: await open(env, `${row.owner}:pending`, row.value),
  };
}

async function finishPending(env, claimedItem, provider, value, now) {
  const encrypted = await seal(env, `${claimedItem.owner}:${provider}`, value);
  const [result] = await env.DB.batch([
    env.DB.prepare(
      `INSERT INTO native_secrets(owner, name, value)
       SELECT ?, ?, ?
       WHERE EXISTS (
         SELECT 1 FROM native_pending
         WHERE id = ? AND owner = ? AND provider = ? AND expires > ?
           AND EXISTS (SELECT 1 FROM native_sessions WHERE owner = ? AND expires > ?)
       )
       ON CONFLICT(owner, name) DO UPDATE SET value = excluded.value`,
    ).bind(
      claimedItem.owner,
      provider,
      encrypted,
      claimedItem.id,
      claimedItem.owner,
      claimedItem.claimed,
      now,
      claimedItem.owner,
      now,
    ),
    env.DB.prepare('DELETE FROM native_pending WHERE id = ? AND provider = ?').bind(
      claimedItem.id,
      claimedItem.claimed,
    ),
  ]);
  need(
    (result.meta?.changes ?? result.changes) === 1,
    409,
    'La vinculación se canceló. Inicia una autorización nueva.',
  );
}

async function discardPending(env, claimedItem) {
  await env.DB.prepare('DELETE FROM native_pending WHERE id = ? AND provider = ?')
    .bind(claimedItem.id, claimedItem.claimed)
    .run();
}

// ---------------------------------------------------------------------------
// OAuth 1.0 & Hevy Grant Verification
// ---------------------------------------------------------------------------

function rfc3986Escape(value) {
  return encodeURIComponent(value).replace(/[!'()*]/g, (c) => '%' + c.charCodeAt(0).toString(16).toUpperCase());
}

export async function signOAuth(url, method, credentials, token, extra = {}, now = Math.floor(Date.now() / 1000)) {
  const parsed = new URL(url);
  const oauth = {
    oauth_consumer_key: credentials.id,
    oauth_nonce: randomToken(),
    oauth_signature_method: 'HMAC-SHA1',
    oauth_timestamp: String(now),
    oauth_version: '1.0',
    ...extra,
  };
  if (token) {
    oauth.oauth_token = token.oauth_token;
  }

  const pairs = [...parsed.searchParams, ...Object.entries(oauth)]
    .map(([k, v]) => [rfc3986Escape(k), rfc3986Escape(v)])
    .sort((a, b) => (a[0] < b[0] ? -1 : a[0] > b[0] ? 1 : a[1] < b[1] ? -1 : a[1] > b[1] ? 1 : 0));

  const baseString = [
    method.toUpperCase(),
    rfc3986Escape(parsed.origin + parsed.pathname),
    rfc3986Escape(pairs.map((p) => p.join('=')).join('&')),
  ].join('&');

  const signingKey = `${rfc3986Escape(credentials.secret)}&${rfc3986Escape(token?.oauth_token_secret || '')}`;
  const cryptoKey = await crypto.subtle.importKey(
    'raw',
    enc.encode(signingKey),
    { name: 'HMAC', hash: 'SHA-1' },
    false,
    ['sign'],
  );
  oauth.oauth_signature = b64(await crypto.subtle.sign('HMAC', cryptoKey, enc.encode(baseString)));

  return (
    'OAuth ' +
    Object.entries(oauth)
      .map(([k, v]) => `${rfc3986Escape(k)}="${rfc3986Escape(v)}"`)
      .join(', ')
  );
}

function nativeReturn(success, provider) {
  return new Response(null, {
    status: 302,
    headers: {
      Location: `athletelab://oauth?success=${success ? '1' : '0'}&provider=${provider}`,
      'Cache-Control': 'no-store',
    },
  });
}

export async function verifyHevyGrant(secret, value, scope, now = Math.floor(Date.now() / 1000)) {
  try {
    if (!secret || value.length > 4096) return null;
    const parts = value.split('.');
    if (parts.length !== 2) return null;

    const key = await crypto.subtle.importKey('raw', enc.encode(secret), { name: 'HMAC', hash: 'SHA-256' }, false, [
      'verify',
    ]);
    const signature = unb64(parts[1].replaceAll('-', '+').replaceAll('_', '/'));
    const valid = await crypto.subtle.verify('HMAC', key, signature, enc.encode(parts[0]));
    if (!valid) return null;

    const data = JSON.parse(dec.decode(unb64(parts[0].replaceAll('-', '+').replaceAll('_', '/'))));
    if (
      data.scope !== scope ||
      typeof data.owner !== 'string' ||
      !data.owner ||
      typeof data.state !== 'string' ||
      !/^[A-Za-z0-9_-]{43}$/.test(data.state) ||
      !Number.isInteger(data.expires) ||
      data.expires <= now ||
      data.expires > now + 600
    ) {
      return null;
    }
    return data;
  } catch {
    return null;
  }
}

// ---------------------------------------------------------------------------
// Main Request Handler Factory
// ---------------------------------------------------------------------------

export function createHandler({ fetcher = (...args) => fetch(...args), clock = () => Math.floor(Date.now() / 1000) } = {}) {
  async function providerFetch(url, init = {}) {
    let response;
    try {
      response = await fetcher(url, {
        ...init,
        signal: AbortSignal.timeout(UPSTREAM_TIMEOUT_MS),
        redirect: 'manual',
      });
    } catch (error) {
      console.error('UPSTREAM_TRANSPORT', JSON.stringify({ host: new URL(url).hostname, error: error?.name || 'Error' }));
      throw new Failure(502, 'No se pudo consultar el proveedor.');
    }
    need(
      response.ok,
      response.status === 429 ? 429 : response.status === 400 ? 400 : 502,
      'El proveedor rechazó la consulta. Revisa permisos y cuotas.',
    );
    return response;
  }

  async function systemCredentials(env, provider) {
    const creds = await getSecret(env, 'system', provider);
    need(creds?.id && creds?.secret, 503, 'La autorización de este servicio no está configurada.');
    return creds;
  }

  async function getStravaToken(env, owner, now) {
    const row = await env.DB.prepare("SELECT value FROM native_secrets WHERE owner = ? AND name = 'strava'")
      .bind(owner)
      .first();
    if (!row) return null;

    const token = await open(env, `${owner}:strava`, row.value);
    if (token.expires_at >= now + 120) return token;

    const creds = await systemCredentials(env, 'strava');
    const response = await providerFetch('https://www.strava.com/oauth/token', {
      method: 'POST',
      body: new URLSearchParams({
        client_id: creds.id,
        client_secret: creds.secret,
        refresh_token: token.refresh_token,
        grant_type: 'refresh_token',
      }),
    });
    const refreshed = await response.json();
    // Strava's refresh response omits `athlete`; preserve the original athlete record.
    const updated = { ...token, ...refreshed, athlete: refreshed.athlete ?? token.athlete };
    need(updated.access_token && updated.refresh_token && Number.isFinite(updated.expires_at), 502, 'Token no válido.');

    const encrypted = await seal(env, `${owner}:strava`, updated);
    const saved = await env.DB.prepare(
      "UPDATE native_secrets SET value = ? WHERE owner = ? AND name = 'strava' AND value = ? RETURNING name",
    )
      .bind(encrypted, owner, row.value)
      .first();
    const current = saved ? updated : await getSecret(env, owner, 'strava');
    need(current, 409, 'Strava se desconectó durante la actualización.');
    return current;
  }

  async function callFatSecretProxy(env, input) {
    need(env.FATSECRET_PROXY_TOKEN && env.FATSECRET_PROXY_GATE, 503, 'La autorización de FatSecret no está configurada.');
    const response = await providerFetch(proxyUrl(env, '/api/native-fatsecret'), {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${env.FATSECRET_PROXY_TOKEN}`,
        'OAI-Sites-Authorization': `Bearer ${env.FATSECRET_PROXY_GATE}`,
      },
      body: JSON.stringify(input),
    });
    return response.json();
  }

  async function fetchFatSecretMeals(env, owner, date) {
    const token = await getSecret(env, owner, 'fatsecret');
    if (!token) return null;

    let data;
    if (env.FATSECRET_PROXY_TOKEN) {
      data = await callFatSecretProxy(env, {
        action: 'diary',
        token: token.oauth_token,
        tokenSecret: token.oauth_token_secret,
        date,
      });
    } else {
      const creds = await systemCredentials(env, 'fatsecret');
      const days = Math.floor(Date.parse(`${date}T00:00:00Z`) / 86400000);
      const endpoint = `https://platform.fatsecret.com/rest/food-entries/v2?${new URLSearchParams({
        date: String(days),
        format: 'json',
      })}`;
      const response = await providerFetch(endpoint, {
        headers: { Authorization: await signOAuth(endpoint, 'GET', creds, token) },
      });
      data = await response.json();
    }

    need(data && typeof data === 'object' && !data.error && Object.hasOwn(data, 'food_entries'), 502, 'FatSecret no confirmó el diario.');
    let entries = data.food_entries?.food_entry ?? [];
    if (!Array.isArray(entries)) entries = [entries];

    const seen = new Set();
    const parseNonNegative = (v) => {
      const n = Number(v ?? 0);
      need(Number.isFinite(n) && n >= 0, 502, 'Valor nutricional inválido.');
      return n;
    };

    return entries
      .map((entry) => {
        need(entry && entry.food_entry_id, 502, 'Formato de diario inválido.');
        const id = String(entry.food_entry_id);
        if (seen.has(id)) return null;
        seen.add(id);
        const rawMeal = String(entry.meal || '').toLowerCase();
        return {
          id,
          title: entry.food_entry_name || entry.food_entry_description || 'Alimento',
          mealType: ['breakfast', 'lunch', 'dinner', 'other'].includes(rawMeal) ? rawMeal : 'other',
          servingDescription: typeof entry.food_entry_description === 'string' ? entry.food_entry_description : null,
          calories: parseNonNegative(entry.calories),
          protein: parseNonNegative(entry.protein),
          carbs: parseNonNegative(entry.carbohydrate),
          fat: parseNonNegative(entry.fat),
        };
      })
      .filter(Boolean);
  }

  async function fetchHevySessions(env, hevy) {
    const response = await providerFetch(proxyUrl(env, '/api/native-hevy'), {
      method: 'POST',
      headers: {
        'Content-Type': 'application/json',
        Authorization: `Bearer ${env.FATSECRET_PROXY_TOKEN}`,
        'OAI-Sites-Authorization': `Bearer ${env.FATSECRET_PROXY_GATE}`,
      },
      body: JSON.stringify({ owner: hevy.webOwner }),
    });
    const data = await response.json();
    need(
      Array.isArray(data.sessions) &&
        data.sessions.every((s) => s.source === 'Hevy' && s.id && s.date && Number.isFinite(s.minutes) && s.minutes > 0),
      502,
      'Formato de Hevy inválido.',
    );
    return {
      sessions: data.sessions,
      lastImportAt: data.lastImportAt || null,
    };
  }

  async function fetchStravaSessions(env, owner, now) {
    const token = await getStravaToken(env, owner, now);
    need(token, 409, 'Strava se desconectó.');

    const after = String(now - 30 * 86400);
    const sessions = [];
    for (let page = 1; page <= STRAVA_MAX_PAGES; page++) {
      const response = await providerFetch(
        `https://www.strava.com/api/v3/athlete/activities?per_page=${STRAVA_PAGE_SIZE}&page=${page}&after=${after}`,
        { headers: { Authorization: `Bearer ${token.access_token}` } },
      );
      const entries = await response.json();
      need(Array.isArray(entries), 502, 'Formato de actividades inválido.');
      for (const a of entries) {
        const sport = STRAVA_SPORT_MAP[a.sport_type || a.type] || 'Actividad';
        sessions.push({
          id: `strava-${a.id}`,
          title: a.name || sport,
          sport,
          date: a.start_date,
          minutes: a.elapsed_time / 60,
          distance: a.distance,
          source: 'Strava',
          detail: 'Registro de Strava.',
          averageHR: a.average_heartrate,
          maximumHR: a.max_heartrate,
        });
      }
      if (entries.length < STRAVA_PAGE_SIZE) break;
    }
    return sessions;
  }

  return async function handler(request, env) {
    const now = clock();
    const url = new URL(request.url);
    const path = url.pathname;

    try {
      // Public health endpoint
      if (path === '/' || path === '/health') {
        need(request.method === 'GET', 405, 'Método no permitido.');
        const [fatsecretSystem, stravaSystem] = await Promise.all([
          env.FATSECRET_PROXY_TOKEN ? Promise.resolve(true) : getSecret(env, 'system', 'fatsecret'),
          getSecret(env, 'system', 'strava'),
        ]);
        return jsonResponse({
          service: 'Athlete Lab API',
          ok: true,
          version: '1.1.0',
          fatsecretConfigured: Boolean(env.FATSECRET_PROXY_TOKEN || fatsecretSystem),
          stravaConfigured: Boolean(stravaSystem),
        });
      }

      // Admin provider configuration
      if (path === '/internal/configure') {
        need(request.method === 'POST', 405, 'Método no permitido.');
        const supplied = request.headers.get('authorization') || '';
        need(
          env.ADMIN_TOKEN && (await sha256Hex(supplied)) === (await sha256Hex(`Bearer ${env.ADMIN_TOKEN}`)),
          403,
          'Acceso denegado.',
        );
        const data = await readJsonBody(request);
        need(
          ['fatsecret', 'strava'].includes(data.provider) &&
            typeof data.id === 'string' &&
            data.id.length > 0 &&
            data.id.length < 512 &&
            typeof data.secret === 'string' &&
            data.secret.length >= 8 &&
            data.secret.length < 1024,
          400,
          'Configuración inválida.',
        );
        await putSecret(env, 'system', data.provider, { id: data.id, secret: data.secret });
        return jsonResponse({ ok: true, provider: data.provider });
      }

      // Device session issuance
      if (path === '/auth/device') {
        need(request.method === 'POST', 405, 'Método no permitido.');
        await checkRateLimit(env, `auth:${request.headers.get('cf-connecting-ip') || 'unknown'}`, 30, 60, now);
        await env.DB.prepare('DELETE FROM native_limits WHERE expires < ?').bind(now).run();
        const data = await readJsonBody(request);
        need(
          typeof data.installation_key === 'string' && /^[a-f0-9]{64}$/.test(data.installation_key),
          400,
          'Identificador de instalación inválido.',
        );
        const owner = await sha256Hex(data.installation_key);
        const token = randomToken();
        await env.DB.prepare('DELETE FROM native_sessions WHERE expires < ?').bind(now).run();
        await env.DB.prepare('INSERT INTO native_sessions(digest, owner, expires) VALUES(?, ?, ?)')
          .bind(await sha256Hex(token), owner, now + 7 * 86400)
          .run();
        return jsonResponse({ token });
      }

      // OAuth callbacks
      if (path === '/oauth/hevy/callback') {
        const state = url.searchParams.get('state') || '';
        if (url.searchParams.has('denied')) {
          await discardPending(env, await claimPending(env, 'hevy', state, now));
          return nativeReturn(false, 'hevy');
        }
        const grantSecret = env.HEVY_GRANT_SECRET || env.FATSECRET_PROXY_TOKEN;
        const grant = await verifyHevyGrant(grantSecret, url.searchParams.get('grant') || '', 'hevy-read', now);
        need(grant && grant.state === state, 403, 'Autorización de Hevy inválida o caducada.');
        const claimed = await claimPending(env, 'hevy', state, now);
        await finishPending(env, claimed, 'hevy', { webOwner: grant.owner }, clock());
        return nativeReturn(true, 'hevy');
      }

      if (path === '/oauth/fatsecret/callback') {
        const identifier = url.searchParams.get('oauth_token') || url.searchParams.get('denied') || '';
        const claimed = await claimPending(env, 'fatsecret', identifier, now);
        if (url.searchParams.has('denied')) {
          await discardPending(env, claimed);
          return nativeReturn(false, 'fatsecret');
        }
        const verifier = url.searchParams.get('oauth_verifier');
        need(verifier, 400, 'Falta el código de autorización.');
        try {
          let token;
          if (env.FATSECRET_PROXY_TOKEN) {
            token = await callFatSecretProxy(env, {
              action: 'access_token',
              token: claimed.value.oauth_token,
              tokenSecret: claimed.value.oauth_token_secret,
              verifier,
            });
          } else {
            const creds = await systemCredentials(env, 'fatsecret');
            const endpoint = 'https://authentication.fatsecret.com/oauth/access_token';
            const response = await providerFetch(endpoint, {
              headers: {
                Authorization: await signOAuth(endpoint, 'GET', creds, claimed.value, { oauth_verifier: verifier }, now),
              },
            });
            token = Object.fromEntries(new URLSearchParams(await response.text()));
          }
          need(token.oauth_token && token.oauth_token_secret, 502, 'Token no válido.');
          await finishPending(env, claimed, 'fatsecret', token, clock());
          return nativeReturn(true, 'fatsecret');
        } catch {
          await discardPending(env, claimed);
          return nativeReturn(false, 'fatsecret');
        }
      }

      if (path === '/oauth/strava/callback') {
        const claimed = await claimPending(env, 'strava', url.searchParams.get('state') || '', now);
        if (url.searchParams.has('error')) {
          await discardPending(env, claimed);
          return nativeReturn(false, 'strava');
        }
        try {
          const scopes = (url.searchParams.get('scope') || '').split(',');
          need(
            url.searchParams.get('code') && scopes.some((s) => ['activity:read', 'activity:read_all'].includes(s)),
            400,
            'Permiso insuficiente.',
          );
          const creds = await systemCredentials(env, 'strava');
          const response = await providerFetch('https://www.strava.com/oauth/token', {
            method: 'POST',
            body: new URLSearchParams({
              client_id: creds.id,
              client_secret: creds.secret,
              code: url.searchParams.get('code'),
              grant_type: 'authorization_code',
            }),
          });
          const token = await response.json();
          need(token.access_token && token.refresh_token && Number.isFinite(token.expires_at), 502, 'Token no válido.');
          await finishPending(env, claimed, 'strava', token, clock());
          return nativeReturn(true, 'strava');
        } catch {
          await discardPending(env, claimed);
          return nativeReturn(false, 'strava');
        }
      }

      // Authenticated API routes
      need(path.startsWith('/api/'), 404, 'Ruta no encontrada.');
      const owner = await authenticate(env, request, now);

      if (path.startsWith('/api/connect/')) {
        need(request.method === 'POST', 405, 'Método no permitido.');
        const provider = path.slice('/api/connect/'.length);
        need(['fatsecret', 'strava', 'hevy'].includes(provider), 404, 'Servicio desconocido.');
        await checkRateLimit(env, `connect:${owner}`, 8, 300, now);

        if (provider === 'hevy') {
          need(env.FATSECRET_PROXY_TOKEN && env.FATSECRET_PROXY_GATE, 503, 'La vinculación de Hevy no está configurada.');
          await checkRateLimit(env, `hevy-pair:${request.headers.get('cf-connecting-ip') || 'unknown'}`, 12, 300, now);
          const input = await readJsonBody(request);
          const code = String(input.code || '').toUpperCase().replace(/[\s-]/g, '');
          need(/^[A-F0-9]{12}$/.test(code), 400, 'Introduce el código de vinculación de 12 caracteres.');

          const operation = randomToken();
          await createPending(env, owner, 'hevy', operation, {}, now);
          const pairing = await claimPending(env, 'hevy', operation, now);
          try {
            let response;
            try {
              response = await providerFetch(proxyUrl(env, '/api/native-hevy'), {
                method: 'POST',
                headers: {
                  'Content-Type': 'application/json',
                  Authorization: `Bearer ${env.FATSECRET_PROXY_TOKEN}`,
                  'OAI-Sites-Authorization': `Bearer ${env.FATSECRET_PROXY_GATE}`,
                },
                body: JSON.stringify({ action: 'redeem', code }),
              });
            } catch (error) {
              if (error.status === 429) throw error;
              throw new Failure(
                error.status === 400 ? 400 : 503,
                error.status === 400
                  ? 'Código incorrecto, caducado o ya utilizado.'
                  : 'El servicio de Hevy no está disponible. Conserva tu código e inténtalo más tarde.',
              );
            }
            const linked = await response.json();
            need(typeof linked.owner === 'string' && linked.owner, 502, 'El servidor no confirmó el vínculo.');
            await finishPending(env, pairing, 'hevy', { webOwner: linked.owner }, clock());
            return jsonResponse({ connected: true });
          } finally {
            await discardPending(env, pairing);
          }
        }

        const creds = provider === 'fatsecret' && env.FATSECRET_PROXY_TOKEN ? null : await systemCredentials(env, provider);
        if (provider === 'fatsecret') {
          const operation = randomToken();
          await createPending(env, owner, provider, operation, {}, now);
          const reservation = await claimPending(env, provider, operation, now);
          try {
            const callback = `${url.origin}/oauth/fatsecret/callback`;
            let token;
            if (env.FATSECRET_PROXY_TOKEN) {
              token = await callFatSecretProxy(env, { action: 'request_token', callback });
            } else {
              const endpoint = 'https://authentication.fatsecret.com/oauth/request_token';
              const response = await providerFetch(endpoint, {
                method: 'POST',
                headers: {
                  Authorization: await signOAuth(endpoint, 'POST', creds, null, { oauth_callback: callback }, now),
                },
              });
              token = Object.fromEntries(new URLSearchParams(await response.text()));
            }
            need(token.oauth_token && token.oauth_token_secret, 502, 'FatSecret no confirmó la autorización.');
            const id = await sha256Hex(token.oauth_token);
            const value = await seal(env, `${owner}:pending`, token);
            const saved = await env.DB.prepare(
              'UPDATE native_pending SET id = ?, provider = ?, value = ? WHERE id = ? AND owner = ? AND provider = ? AND expires > ? RETURNING id',
            )
              .bind(id, provider, value, reservation.id, owner, reservation.claimed, clock())
              .first();
            need(saved, 409, 'La vinculación se canceló. Inicia una autorización nueva.');
            return jsonResponse({
              url: `https://authentication.fatsecret.com/oauth/authorize?${new URLSearchParams({
                oauth_token: token.oauth_token,
              })}`,
            });
          } finally {
            await discardPending(env, reservation);
          }
        }

        const state = randomToken();
        await createPending(env, owner, provider, state, {}, now);
        return jsonResponse({
          url: `https://www.strava.com/oauth/mobile/authorize?${new URLSearchParams({
            client_id: creds.id,
            redirect_uri: `${url.origin}/oauth/strava/callback`,
            response_type: 'code',
            scope: 'read,activity:read_all',
            state,
            approval_prompt: 'auto',
          })}`,
        });
      }

      if (path === '/api/nutrition') {
        need(request.method === 'POST', 405, 'Método no permitido.');
        await checkRateLimit(env, `nutrition:${owner}`, 30, 60, now);
        const input = await readJsonBody(request);
        validateCalendarDate(input.date);

        const connected = Boolean(await getSecret(env, owner, 'fatsecret'));
        try {
          const entries = await fetchFatSecretMeals(env, owner, input.date);
          return jsonResponse({
            meals: entries || [],
            mealStatus: entries === null ? 'unconnected' : 'complete',
            connected,
          });
        } catch {
          return jsonResponse({
            meals: [],
            mealStatus: 'error',
            connected,
            error:
              'FatSecret no pudo actualizar este día. Se conservan los alimentos disponibles. Vuelve a deslizar hacia abajo para reintentar.',
          });
        }
      }

      if (path === '/api/sync') {
        need(request.method === 'POST', 405, 'Método no permitido.');
        await checkRateLimit(env, `sync:${owner}`, 30, 60, now);
        const input = await readJsonBody(request);
        validateCalendarDate(input.date);

        const includeNutrition = input.includeNutrition !== false && input.includeNutrition !== 'false';
        const [fatsecretSecret, hevySecret, stravaSecret] = await Promise.all([
          getSecret(env, owner, 'fatsecret'),
          getSecret(env, owner, 'hevy'),
          getSecret(env, owner, 'strava'),
        ]);

        const warnings = [];
        const [foodResult, hevyResult, stravaResult] = await Promise.all([
          (async () => {
            if (!includeNutrition || !fatsecretSecret) {
              return { meals: [], mealStatus: 'unconnected' };
            }
            try {
              const values = await fetchFatSecretMeals(env, owner, input.date);
              return { meals: values ?? [], mealStatus: values === null ? 'unconnected' : 'complete' };
            } catch {
              warnings.push('FatSecret: no se pudo actualizar el diario. Revisa permisos y cuotas.');
              return { meals: [], mealStatus: 'error' };
            }
          })(),
          (async () => {
            if (!hevySecret) {
              return { sessions: [], status: 'unconnected', lastImportAt: null };
            }
            try {
              const data = await fetchHevySessions(env, hevySecret);
              return { sessions: data.sessions, status: 'complete', lastImportAt: data.lastImportAt };
            } catch {
              warnings.push(
                'Hevy: no se pudo consultar la importación de tu espacio privado. Se conservan tus entrenamientos anteriores.',
              );
              return { sessions: [], status: 'error', lastImportAt: null };
            }
          })(),
          (async () => {
            if (!stravaSecret) {
              return { sessions: [], status: 'unconnected' };
            }
            try {
              const stravaSessions = await fetchStravaSessions(env, owner, now);
              return { sessions: stravaSessions, status: 'complete' };
            } catch {
              warnings.push('Strava: no se pudieron consultar las actividades.');
              return { sessions: [], status: 'error' };
            }
          })(),
        ]);

        return jsonResponse({
          sessions: [...hevyResult.sessions, ...stravaResult.sessions],
          meals: foodResult.meals,
          mealStatus: foodResult.mealStatus,
          hevyStatus: hevyResult.status,
          hevyLastImportAt: hevyResult.lastImportAt,
          stravaStatus: stravaResult.status,
          warnings,
          connections: {
            fatsecret: Boolean(fatsecretSecret),
            strava: Boolean(stravaSecret),
            hevy: Boolean(hevySecret),
          },
        });
      }

      if (path.startsWith('/api/activities/strava/')) {
        need(request.method === 'GET', 405, 'Método no permitido.');
        const id = path.split('/').pop();
        need(/^\d+$/.test(id), 400, 'Actividad inválida.');
        await checkRateLimit(env, `strava-detail:${owner}`, 60, 60, now);

        const token = await getStravaToken(env, owner, now);
        need(token, 403, 'Autoriza Strava primero.');
        const headers = { Authorization: `Bearer ${token.access_token}` };

        const [activityResponse, streamsResponse] = await Promise.all([
          providerFetch(`https://www.strava.com/api/v3/activities/${id}`, { headers }),
          providerFetch(
            `https://www.strava.com/api/v3/activities/${id}/streams?keys=time,heartrate,latlng&key_by_type=true`,
            { headers },
          ),
        ]);
        const [activity, streams] = await Promise.all([activityResponse.json(), streamsResponse.json()]);
        need(
          activity.athlete?.id && String(activity.athlete.id) === String(token.athlete?.id),
          403,
          'Actividad no autorizada.',
        );

        const times = streams.time?.data || [];
        const rates = streams.heartrate?.data || [];
        const points = streams.latlng?.data || [];
        return jsonResponse({
          calories: activity.calories ?? null,
          averageHR: activity.average_heartrate ?? null,
          maximumHR: activity.max_heartrate ?? null,
          heart: times.slice(0, rates.length).map((seconds, i) => ({ seconds, bpm: rates[i] })),
          route: points
            .filter((p) => Array.isArray(p) && p.length === 2 && Math.abs(p[0]) <= 90 && Math.abs(p[1]) <= 180)
            .map((p) => ({ latitude: p[0], longitude: p[1] })),
        });
      }

      if (path === '/api/device') {
        need(request.method === 'DELETE', 405, 'Método no permitido.');
        await env.DB.batch([
          env.DB.prepare('DELETE FROM native_pending WHERE owner = ?').bind(owner),
          env.DB.prepare('DELETE FROM native_secrets WHERE owner = ?').bind(owner),
          env.DB.prepare('DELETE FROM native_sessions WHERE owner = ?').bind(owner),
        ]);
        return jsonResponse({ ok: true });
      }

      if (path.startsWith('/api/connections/')) {
        need(request.method === 'DELETE', 405, 'Método no permitido.');
        const provider = path.split('/').pop();
        need(['fatsecret', 'strava', 'hevy'].includes(provider), 404, 'Servicio desconocido.');
        await env.DB.batch([
          env.DB.prepare('DELETE FROM native_secrets WHERE owner = ? AND name = ?').bind(owner, provider),
          env.DB.prepare('DELETE FROM native_pending WHERE owner = ? AND provider IN (?, ?)').bind(
            owner,
            provider,
            `${provider}:claimed`,
          ),
        ]);
        return jsonResponse({ ok: true });
      }

      if (path === '/api/logout') {
        need(request.method === 'POST', 405, 'Método no permitido.');
        await env.DB.prepare('DELETE FROM native_sessions WHERE digest = ?')
          .bind(await sha256Hex(request.headers.get('authorization').slice(7)))
          .run();
        return jsonResponse({ ok: true });
      }

      throw new Failure(404, 'Ruta no encontrada.');
    } catch (error) {
      const status = error instanceof Failure ? error.status : 500;
      const message = error instanceof Failure ? error.message : 'No se ha podido completar la operación.';
      return jsonResponse({ error: message }, status);
    }
  };
}

export default { fetch: createHandler() };
