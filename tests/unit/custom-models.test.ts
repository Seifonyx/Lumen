// Your own endpoints, models added by ID, and the uncensored tag (lib/ai/custom-models.js).
import assert from 'node:assert/strict';
import { endpointAddress, normalizeCustomModels, sourceOf, testEndpoint } from '../../src/lib/ai/custom-models.js';
import { normalizeKeys, providerEnabled } from '../../src/lib/ai/provider-config.js';
import * as P from '../../src/lib/ai/providers.js';
import { runChat, timeouts } from '../../src/lib/ai/chat.js';
import { forgiveEndpoint, isCoolingDown, isOffline } from '../../src/lib/ai/health.js';
import { AUTO, planRoute, type RouteInput } from '../../src/lib/routing';
import { planLayout } from '../../src/lib/layout-policy';
import { needsSearch } from '../../src/lib/research';
import { searchQuery, searchWeb } from '../../src/lib/web-search';
import { isExcludedModel } from '../../src/lib/ai/model-status.js';
import { createAccountKeyPersistence, type AccountKeyCache } from '../../src/lib/account-key-persistence';
import type { ApiKeys } from '../../src/lib/firebase';
import type { Layout } from '../../src/lib/layouts';
import type { ModelInfo } from '../../src/types';

// Addresses are tidied, and plain http stays on your own network.
assert.equal(endpointAddress(' my-tunnel.trycloudflare.com '), 'https://my-tunnel.trycloudflare.com/v1');
assert.equal(endpointAddress('https://a.test/v1/chat/completions'), 'https://a.test/v1');
assert.equal(endpointAddress('192.168.1.20:11434'), 'http://192.168.1.20:11434/v1');
assert.equal(endpointAddress('http://localhost:1234/v1/'), 'http://localhost:1234/v1');
for (const bad of ['', 'http://example.com/v1', 'ftp://a.test', 'https://user:pass@a.test/v1', 'http://10.evil.com']) assert.throws(() => endpointAddress(bad));

const flags = { tools: false, vision: false, streaming: true, uncensored: true };
const custom = {
  endpoints: [
    { id: 'kaggle01', name: 'Kaggle', baseUrl: 'https://kaggle.test/v1', key: 'fixture-secret', models: [{ id: 'dolphin3:8b', ...flags }] },
    { id: 'homepc01', name: 'PC', baseUrl: 'https://home.test/v1', key: '', models: [{ id: 'whole', ...flags, streaming: false }] },
  ],
  models: [{ provider: 'openrouter', id: 'org/paid-dolphin', ...flags }, { provider: 'openrouter', id: 'org/listed:free', mark: true, ...flags }],
};
assert.deepEqual(normalizeCustomModels(custom), custom);
assert.deepEqual(normalizeCustomModels(undefined), { endpoints: [], models: [] });
assert.deepEqual(normalizeCustomModels({ endpoints: [{ id: '../x', baseUrl: 'https://a.test' }, { id: 'okay1', baseUrl: 'http://evil.com' }], models: [{ provider: 'custom', id: 'a' }, { provider: 'groq', id: '../b' }] }), { endpoints: [], models: [] });
assert.equal(sourceOf('custom:kaggle01/a/b'), 'custom:kaggle01');
assert.equal(sourceOf('groq:x/y'), 'groq');

// A stand-in for each server.
let kaggleUp = true;
const calls: { url: string; auth: string | null; body: any }[] = [];
const sse = (text: string) => new Response(`data: ${JSON.stringify({ choices: [{ delta: { content: text }, finish_reason: 'stop' }] })}\n\ndata: [DONE]\n\n`);
globalThis.fetch = (async (input: any, opts: any = {}) => {
  const url = String(input), body = opts.body ? JSON.parse(opts.body) : null;
  calls.push({ url, auth: new Headers(opts.headers).get('authorization'), body });
  if (url.startsWith('https://openrouter.ai')) return url.endsWith('/models')
    ? Response.json({ data: [{ id: 'org/listed:free', pricing: { prompt: '0', completion: '0' } }, { id: 'org/plain:free', pricing: { prompt: '0', completion: '0' } }, { id: 'org/paid-dolphin', pricing: { prompt: '1', completion: '1' } }] })
    : sse(`Router ${body.model}`);
  if (url.startsWith('https://kaggle.test') && !kaggleUp) return new Response('error code: 1033', { status: 530 });
  if (url.startsWith('https://gone.test')) throw new TypeError('Failed to fetch');
  if (url === 'https://ollama.test/api/show') return Response.json({ capabilities: ['completion', 'tools'], model_info: { 'llama.context_length': 131072 } });
  if (url === 'https://studio.test/api/v0/models') return Response.json({ data: [{ id: 'a', type: 'vlm', capabilities: ['tool_use'], max_context_length: 4096 }] });
  if (url.endsWith('/v1/models')) return Response.json({ data: [{ id: 'a' }, { id: 'nomic-embed-text' }] });
  if (url.endsWith('/chat/completions')) return body.stream ? sse('Hello') : Response.json({ choices: [{ message: { content: '<think>Hm</think>Whole' } }] });
  return new Response('', { status: 404 });
}) as typeof fetch;

// Testing a connection reads what each server says; tools stay off when it says nothing.
assert.deepEqual(await testEndpoint({ baseUrl: 'ollama.test', key: '' }), [{ id: 'a', ...flags, tools: true, context: 131072 }]);
assert.deepEqual(await testEndpoint({ baseUrl: 'studio.test', key: '' }), [{ id: 'a', ...flags, tools: true, vision: true, context: 4096 }]);
assert.deepEqual(await testEndpoint({ baseUrl: 'plain.test', key: 'k' }), [{ id: 'a', ...flags }]);
await assert.rejects(testEndpoint({ baseUrl: 'gone.test', key: '', name: 'Kaggle' }), /Kaggle is offline/);
await assert.rejects(testEndpoint({ baseUrl: 'https://plain.test/other', key: '' }), /no model list/);

// The catalogue: endpoints and models by ID join it, marks apply, and nothing paid slips in by listing.
const keys = { openrouter: 'fixture-router', customModels: custom } as unknown as ApiKeys;
assert(providerEnabled('custom', normalizeKeys(keys)));
P.setKeys(keys);
const raw = await P.catalog({ refresh: true });
const catalog = P.resolveCatalog(raw, []).models as ModelInfo[];
const get = (id: string) => catalog.find((m) => m.id === id);
assert.deepEqual(catalog.map((m) => m.id).sort(), ['custom:homepc01/whole', 'custom:kaggle01/dolphin3:8b', 'openrouter:org/listed:free', 'openrouter:org/paid-dolphin', 'openrouter:org/plain:free']);
assert(get('openrouter:org/listed:free')!.uncensored && !get('openrouter:org/plain:free')!.uncensored);
assert.equal(get('custom:kaggle01/dolphin3:8b')!.endpointName, 'Kaggle');
assert(!JSON.stringify(P.resolveCatalog(raw, [])).includes('fixture-secret'));

// A changed address is an overlay change: the providers' lists aren't asked for again, and running work isn't cut off.
const version = P.keyVersion();
P.setKeys({ ...keys, customModels: { ...custom, models: [] } });
assert.equal(P.keyVersion(), version);
P.setKeys(keys);

const ask = async (model: string, fallbacks: string[] = [], options = {}) => {
  const events: any[] = [];
  for await (const ev of runChat({ model, fallbacks, messages: [{ role: 'user', text: 'Hi' }], options } as any, new AbortController().signal)) events.push(ev);
  return events;
};
const said = (events: any[]) => events.filter((e) => e.t === 'text').map((e) => e.text).join('');
calls.length = 0;
assert.equal(said(await ask('custom:kaggle01/dolphin3:8b')), 'Hello');
const sent = calls.find((c) => c.url === 'https://kaggle.test/v1/chat/completions')!;
assert.equal(sent.body.model, 'dolphin3:8b');
assert.equal(sent.auth, 'Bearer fixture-secret');
assert.equal(said(await ask('custom:homepc01/whole')), 'Whole');
assert.equal(calls.find((c) => c.url === 'https://home.test/v1/chat/completions')!.auth, null);

// A server that says you're in its queue is waited for well past the usual limits, and one that goes quiet isn't.
{
  const usual = { ...timeouts }, plain = globalThis.fetch;
  Object.assign(timeouts, { firstResponseMs: 60, idleMs: 60, firstAnswerMs: 60, noAnswerMs: 100 });
  let quiet = false;
  globalThis.fetch = (async (input: any, opts: any = {}) => {
    if (!String(input).endsWith('/chat/completions')) return plain(input, opts);
    const encoder = new TextEncoder();
    return new Response(new ReadableStream({ async start(c) {
      for (let ahead = 7; ahead >= 0; ahead--) { c.enqueue(encoder.encode(`: horde queue_position=${ahead} wait_time=77\n\n`)); await new Promise((r) => setTimeout(r, 35)); }
      if (quiet) return;
      c.enqueue(encoder.encode('data: {"choices":[{"delta":{"content":"My turn"},"finish_reason":"length"}]}\n\ndata: [DONE]\n\n')); c.close();
    } }));
  }) as typeof fetch;
  let events = await ask('custom:kaggle01/dolphin3:8b');
  assert.equal(said(events), 'My turn');
  assert.deepEqual(events.find((e) => e.t === 'waiting'), { t: 'waiting', ahead: 7, seconds: 77 });
  assert(events.some((e) => e.t === 'notice' && /length limit/.test(e.text)));
  quiet = true;
  events = await ask('custom:kaggle01/dolphin3:8b');
  assert.equal(said(events), '');
  assert(events.some((e) => e.t === 'error'));
  Object.assign(timeouts, usual);
  globalThis.fetch = plain;
}

// A dead tunnel: the next model answers, and the endpoint is skipped until it's edited.
kaggleUp = false;
const events = await ask('custom:kaggle01/dolphin3:8b', ['openrouter:org/paid-dolphin'], { preserveOrder: true });
assert.equal(said(events), 'Router org/paid-dolphin');
assert(!events.some((e) => e.t === 'unavailable'));
assert(isOffline('custom:kaggle01/other') && isCoolingDown('custom:kaggle01/dolphin3:8b') && !isOffline('custom:homepc01/whole'));

const input: RouteInput = { selected: AUTO, enabled: catalog.map((m) => m.id), catalog, text: 'hello', files: [], conversationTokens: 10, search: false, blocked: () => false, left: () => null };
const layout: Layout = { id: 'u', name: 'Uncensored', icon: 'layers', description: '', mode: 'order', fallback: 'layout', models: ['custom:kaggle01/dolphin3:8b', 'openrouter:org/paid-dolphin', 'custom:homepc01/whole'] };
let plan = planLayout(layout, input, true);
assert.equal(plan.model, 'openrouter:org/paid-dolphin');
assert.deepEqual(plan.fallbacks, ['custom:homepc01/whole', 'custom:kaggle01/dolphin3:8b']);
forgiveEndpoint('kaggle01');
plan = planLayout(layout, input, true);
assert.equal(plan.model, 'custom:kaggle01/dolphin3:8b');

// Auto never picks a tagged or paid one, even as a fallback; a layout or your own choice can.
plan = planRoute(input);
assert.deepEqual([plan.model, ...plan.fallbacks], ['openrouter:org/plain:free']);
assert.equal(planRoute({ ...input, enabled: layout.models }).model, '');
plan = planRoute({ ...input, selected: 'custom:homepc01/whole' });
assert.deepEqual([plan.model, ...plan.fallbacks], ['custom:homepc01/whole', 'openrouter:org/plain:free']);
assert(layout.models.includes(planLayout({ ...layout, mode: 'auto' }, input, true).model));
assert.deepEqual(planLayout({ ...layout, fallback: 'enabled' }, input, true).fallbacks.filter((id) => !layout.models.includes(id)), ['openrouter:org/plain:free']);

assert(needsSearch('latest news about Cairo') && needsSearch('ما سعر الذهب اليوم') && !needsSearch('Write a poem about the sea'));

// Saving another key never writes endpoints it didn't change, so an old tab can't undo the iPhone's address.
{
  let cache: AccountKeyCache | null = null;
  const writes: any[] = [];
  const store = createAccountKeyPersistence({ readLocal: () => cache, writeLocal: (_u, patch) => { cache = { ...cache, ...patch }; return true; }, enqueueRemote: async (_u, fields) => { writes.push(fields); }, currentUid: () => 'me', isPreview: () => false });
  const clean = (value: object) => normalizeKeys(value) as unknown as ApiKeys;
  store.save('me', clean({ groq: 'a' }));
  assert(!('customModels' in writes[0]));
  store.save('me', clean({ groq: 'a', customModels: custom }));
  assert.deepEqual(writes[1].customModels, custom);
  await new Promise((r) => setTimeout(r, 0));
  const start = store.captureRead('me'), moved = { ...custom, endpoints: [{ ...custom.endpoints[0], baseUrl: 'https://new.test/v1' }] };
  const read = store.reconcileRead('me', start, { ...writes[1], customModels: moved });
  assert.deepEqual(read.customModels, moved);
  store.save('me', clean({ groq: 'b', customModels: moved }));
  assert(!('customModels' in writes[2]));
}
// The web search key is an account field like the GitHub token: written once there is one, and cleared when removed.
{
  let cache: AccountKeyCache | null = null;
  const writes: any[] = [];
  const store = createAccountKeyPersistence({ readLocal: () => cache, writeLocal: (_u, patch) => { cache = { ...cache, ...patch }; return true; }, enqueueRemote: async (_u, fields) => { writes.push(fields); }, currentUid: () => 'me', isPreview: () => false });
  const clean = (value: object) => normalizeKeys(value) as unknown as ApiKeys;
  store.save('me', clean({ groq: 'a' }));
  assert(!('tavilyKey' in writes[0]), 'an account without one is left as it was');
  store.save('me', clean({ groq: 'a', tavily: ' tvly-1 ' }));
  assert.equal(writes[1].tavilyKey, 'tvly-1');
  store.save('me', clean({ groq: 'a' }));
  assert.equal(writes[2].tavilyKey, '');
  assert.equal(store.reconcileRead('me', store.captureRead('me'), { ...writes[1] }).tavilyKey, '', 'a removal still being saved wins over the old copy');
}
const versionNow = P.keyVersion();
P.setKeys({ ...keys, tavily: 'tvly-1' } as ApiKeys);
assert.equal(P.keyVersion(), versionNow, 'a search key asks no provider for its list again');

// Searching: only the words are sent, addresses are checked, and each problem says what to do.
{
  const plain = globalThis.fetch, sentTo: any[] = [];
  let status = 200;
  globalThis.fetch = (async (url: any, opts: any) => { sentTo.push([String(url), new Headers(opts.headers).get('authorization'), JSON.parse(opts.body)]); return Response.json({ results: [{ title: 'Cairo news', url: 'https://news.test/a', content: 'The bridge opened.' }, { title: 'x', url: 'javascript:alert(1)', content: 'no' }, { url: 'https://b.test', content: ' ' }] }, { status }); }) as typeof fetch;
  const go = () => searchWeb('bridge', 'k', new AbortController().signal, true);
  assert.deepEqual(await go(), [{ source: { title: 'Cairo news', url: 'https://news.test/a' }, text: 'The bridge opened.' }]);
  assert.deepEqual([sentTo[0][0], sentTo[0][1], sentTo[0][2].query, sentTo[0][2].search_depth], ['https://api.tavily.com/search', 'Bearer k', 'bridge', 'advanced']);
  for (const [code, words] of [[401, /didn’t accept/], [432, /used up/], [500, /couldn’t be reached/]] as [number, RegExp][]) { status = code; await assert.rejects(go(), words); }
  assert.equal(searchQuery('and tomorrow?', 'Weather in  Cairo today'), 'Weather in Cairo today and tomorrow?');
  globalThis.fetch = plain;
}

// Google's current names: Helium is free, thinks, and is the strongest free one; the largest models need billing.
assert(isExcludedModel('gemini:gemini-4-neon') && isExcludedModel('gemini:gemini-4-carbon') && !isExcludedModel('gemini:gemini-helium') && !isExcludedModel('gemini:gemini-4-hydrogen'));
{
  const gem = (name: string) => ({ id: `gemini:${name}`, provider: 'google', name, label: name, context: 1_048_576, vision: true, pdf: true, thinking: true, search: true }) as ModelInfo;
  const list = [gem('gemini-3.8-flash'), gem('gemini-helium'), gem('gemini-3.5-flash-lite')];
  assert.equal(planRoute({ ...input, catalog: list, enabled: list.map((m) => m.id), text: 'Prove step by step that the square root of 2 is irrational' }).model, 'gemini:gemini-helium');
}
console.log('✓ custom models');
process.exit(0);
