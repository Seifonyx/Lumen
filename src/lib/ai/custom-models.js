// What you added yourself: your own OpenAI-compatible servers (Ollama, LM Studio, vLLM, a notebook behind a tunnel),
// and models added by ID or marked as uncensored. One field of the account document (`customModels`), the same on the
// iPhone (ios/LumenCore/Sources/LumenCore/CustomModels.swift). A server's model is "custom:<endpoint>/<model>".

const MODEL = /^[\w.@\-/:~]+$/;
const LOCAL = /^(?:localhost|.+\.local|(?:127|10)\.\d+\.\d+\.\d+|192\.168\.\d+\.\d+|172\.(?:1[6-9]|2\d|3[01])\.\d+\.\d+)$/i;
const UNCENSORED = /dolphin|uncensored|abliterat|heretic|venice-edition/i;
const text = (value, max) => typeof value === 'string' ? value.trim().slice(0, max) : '';

export const isCustomId = id => typeof id === 'string' && id.startsWith('custom:');
/** What fails together: a provider, or one endpoint of yours. */
export const sourceOf = id => isCustomId(id) ? id.split('/')[0] : String(id).split(':')[0];
export const validModelName = name => typeof name === 'string' && name.length <= 200 && MODEL.test(name) && !name.split('/').some(p => p === '.' || p === '..');
export const newEndpointId = () => globalThis.crypto.randomUUID().replace(/-/g, '').slice(0, 8);

/** The API base from whatever was pasted: "my-tunnel.trycloudflare.com" → "https://my-tunnel.trycloudflare.com/v1". */
export function endpointAddress(value) {
  let input = text(value, 2048);
  const invalid = () => new Error('Enter the server’s address, like https://my-tunnel.trycloudflare.com.');
  if (!input) throw invalid();
  if (!input.includes('://')) input = `${LOCAL.test(input.split(/[/:]/)[0]) ? 'http' : 'https'}://${input}`;
  let url;
  try { url = new URL(input); } catch { throw invalid(); }
  if (!/^https?:$/.test(url.protocol) || !url.hostname || url.username || url.password) throw invalid();
  // Plain http only on your own network, so a key never crosses the internet unencrypted.
  if (url.protocol === 'http:' && !LOCAL.test(url.hostname)) throw new Error('Use https for a server on the internet. Plain http works only on your own network.');
  const path = url.pathname.replace(/\/+$/, '').replace(/\/(?:chat\/completions|models)$/, '');
  return `${url.origin}${path || '/v1'}`;
}

function model(value) {
  if (!value || typeof value !== 'object' || !validModelName(value.id)) return null;
  const name = text(value.name, 160);
  return { id: value.id, ...(name ? { name } : {}), tools: value.tools === true, vision: value.vision === true, streaming: value.streaming !== false,
    uncensored: value.uncensored !== false, ...(Number.isSafeInteger(value.context) && value.context > 0 ? { context: value.context } : {}) };
}
const unique = (items, key) => [...new Map(items.map(item => [key(item), item])).values()];

export function normalizeCustomModels(value) {
  const list = items => Array.isArray(items) ? items : [];
  const endpoints = list(value?.endpoints).flatMap(e => {
    if (!/^[a-z0-9]{4,32}$/.test(e?.id || '')) return [];
    try {
      return [{ id: e.id, name: text(e.name, 80) || 'Custom endpoint', baseUrl: endpointAddress(e.baseUrl), key: text(e.key, 4096), models: unique(list(e.models).map(model).filter(Boolean), m => m.id) }];
    } catch { return []; }
  });
  const models = list(value?.models).flatMap(m => {
    const clean = model(m);
    return clean && /^[a-z]+$/.test(m.provider || '') && m.provider !== 'custom' ? [{ provider: m.provider, ...clean, ...(m.mark === true ? { mark: true } : {}) }] : [];
  });
  return { endpoints: unique(endpoints, e => e.id), models: unique(models, m => `${m.provider}:${m.id}`) };
}

/** The endpoint and the server's own model name behind "custom:<endpoint>/<model>" (without its "custom:"). */
export function customTarget(name, custom) {
  const at = String(name).indexOf('/');
  const endpoint = at > 0 && custom?.endpoints?.find(e => e.id === name.slice(0, at));
  return endpoint ? { endpoint, model: name.slice(at + 1) } : null;
}

const entry = (id, provider, name, m, label) => ({
  id, provider, name, label: m.name || label(m.id), context: m.context || null, vision: m.vision, pdf: false, thinking: false, search: false,
  tools: m.tools, uncensored: m.uncensored, addedByHand: true,
  metadata: { source: 'user', fields: { context: m.context ? 'user' : 'unknown', vision: 'user', tools: 'user' } },
});

/** The providers' lists with what you added: marks applied, models added by ID, then your endpoints'. */
export function withCustomModels(models, custom, { connected = () => true, label = id => id } = {}) {
  const marks = new Map((custom?.models || []).map(m => [`${m.provider}:${m.id}`, m]));
  const listed = models.filter(m => !m.addedByHand).map(m => ({ ...m, uncensored: marks.get(m.id)?.uncensored ?? UNCENSORED.test(m.name) }));
  const known = new Set(listed.map(m => m.id));
  const added = [...marks].filter(([id, m]) => !m.mark && !known.has(id) && connected(m.provider))
    .map(([id, m]) => entry(id, m.provider, m.id, m, label));
  const own = (custom?.endpoints || []).flatMap(e => e.models.map(m => ({
    ...entry(`custom:${e.id}/${m.id}`, 'custom', `${e.id}/${m.id}`, m, label), endpoint: e.baseUrl, endpointName: e.name,
    // A server that doesn't stream still answers: its whole reply arrives at once (openStream).
    ...(m.streaming ? {} : { whole: true }),
  })));
  return [...listed, ...added, ...own];
}

/** Auto never picks an uncensored model, nor one added by ID that costs money. Both answer only when you choose them. */
export const allowedInAuto = m => !m || !(m.uncensored || (m.addedByHand && m.provider !== 'custom' && !m.id.endsWith(':free')));

// ---------------------------------------------------------------- Reaching a server

/** How long a server gets to say it's there. The model itself may take longer to start. */
const PATIENCE_MS = 4000;
/** What a tunnel or proxy answers when nothing is behind it (Cloudflare's 52x and 530). */
const isDown = status => status === 502 || status === 504 || (status >= 520 && status <= 530);
const offline = endpoint => {
  const blocked = globalThis.location?.protocol === 'https:' && endpoint.baseUrl.startsWith('http://') && !/\/\/(?:localhost|127\.)/.test(endpoint.baseUrl);
  return Object.assign(new Error(blocked ? `${endpoint.name} uses plain http, which browsers block here. Use an https address, or the iPhone app.`
    : `${endpoint.name} is offline or doesn’t allow this site. Check that its server and tunnel are running, its address is current, and CORS is on.`), { status: 'offline' });
};
const send = (endpoint, path, { signal, body, base = endpoint.baseUrl }) => fetch(base + path, {
  method: body ? 'POST' : 'GET', signal, credentials: 'omit', redirect: 'error', referrerPolicy: 'no-referrer',
  headers: { ...(endpoint.key ? { authorization: `Bearer ${endpoint.key}` } : {}), ...(body ? { 'content-type': 'application/json' } : {}) },
  ...(body ? { body: JSON.stringify(body) } : {}),
});

/** A chat request to your server. It's asked for its model list alongside, which an online server answers at once even
 *  while a model loads, so an offline one fails in seconds. */
export async function customChat(endpoint, body, signal, patience = PATIENCE_MS) {
  const attempt = new AbortController();
  const stop = AbortSignal.any([signal, attempt.signal]);
  const check = send(endpoint, '/models', { signal: AbortSignal.any([stop, AbortSignal.timeout(patience)]) })
    .then(res => { void res.body?.cancel().catch(() => {}); return !isDown(res.status); }, () => signal.aborted);
  const down = new Promise((_, reject) => { void check.then(up => { if (!up) reject(offline(endpoint)); }); });
  down.catch(() => {});
  try {
    const res = await Promise.race([send(endpoint, '/chat/completions', { signal: stop, body }), down]);
    if (isDown(res.status)) throw offline(endpoint);
    return res;
  } catch (error) {
    attempt.abort();
    if (signal.aborted || error.status === 'offline') throw error;
    throw offline(endpoint);
  }
}

/** "Test connection": the chat models a server lists, and what it says they can do. */
export async function testEndpoint(value, signal) {
  const endpoint = { name: 'This server', key: '', ...value, baseUrl: endpointAddress(value.baseUrl) };
  const limit = AbortSignal.any([signal || new AbortController().signal, AbortSignal.timeout(15_000)]);
  let res;
  try { res = await send(endpoint, '/models', { signal: AbortSignal.any([limit, AbortSignal.timeout(8000)]) }); }
  catch (error) { if (signal?.aborted) throw error; throw offline(endpoint); }
  if (isDown(res.status)) throw offline(endpoint);
  if (res.status === 401 || res.status === 403) throw new Error(`${endpoint.name} didn’t accept this API key.`);
  const json = res.ok ? await res.json().catch(() => null) : null;
  const items = Array.isArray(json) ? json : json?.data;
  if (!Array.isArray(items)) throw new Error(res.ok || res.status === 404 ? `${endpoint.name} answered, but there’s no model list at this address. Most end in /v1.` : `${endpoint.name} could not list its models (${res.status}).`);
  const models = items.filter(m => validModelName(m?.id) && !/embed|rerank|whisper|(?:^|[-/])tts/i.test(m.id))
    .map(m => model({ id: m.id, context: m.max_model_len || m.context_length || m.context_window || m.max_context_length }));
  if (!models.length) return models;
  // What each model can do, from servers that say: Ollama per model, LM Studio in its own list.
  const base = endpoint.baseUrl.replace(/\/v1$/, '');
  const ask = async (path, body) => { try { const r = await send(endpoint, path, { signal: limit, body, base }); return r.ok ? await r.json() : null; } catch { return null; } };
  const learn = (m, shown) => {
    if (Array.isArray(shown?.capabilities)) { m.tools = shown.capabilities.includes('tools'); m.vision = shown.capabilities.includes('vision'); }
    const context = Object.entries(shown?.model_info || {}).find(([k]) => k.endsWith('.context_length'))?.[1];
    if (Number.isSafeInteger(context) && context > 0) m.context = context;
  };
  const first = await ask('/api/show', { model: models[0].id });
  if (first) {
    learn(models[0], first);
    await Promise.all(models.slice(1, 31).map(async m => learn(m, await ask('/api/show', { model: m.id }))));
  } else {
    const studio = (await ask('/api/v0/models'))?.data;
    if (Array.isArray(studio)) for (const m of models) {
      const s = studio.find(item => item?.id === m.id);
      if (!s) continue;
      m.vision = s.type === 'vlm';
      m.tools = Array.isArray(s.capabilities) && s.capabilities.includes('tool_use');
      const context = s.loaded_context_length || s.max_context_length;
      if (Number.isSafeInteger(context) && context > 0) m.context = context;
    }
  }
  return models;
}
