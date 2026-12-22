// Your own servers and the models you add by ID (lib/ai/custom-models.js). Used by Router → Providers and Settings →
// API keys; both save through the same path as every other key.
import { useEffect, useRef, useState } from 'react';
import { Check, ChevronDown, Loader2, Plus, X } from 'lucide-react';
import { endpointAddress, newEndpointId, testEndpoint, validModelName } from '../lib/ai/custom-models.js';
import type { CustomEndpoint, CustomModel, CustomModels as Saved } from '../types';
import { useStore } from '../store';

const EMPTY: Saved = { endpoints: [], models: [] };
const newModel = (id: string, uncensored = true): CustomModel => ({ id, tools: false, vision: false, streaming: true, uncensored });

function useCustom() {
  const custom = useStore((s) => s.keys.customModels) || EMPTY;
  const save = async (next: Saved) => {
    const { keys, saveApiKeys, toast } = useStore.getState();
    try { await saveApiKeys({ ...keys, customModels: next }); return true; }
    catch (e) { toast(`Couldn't save: ${(e as Error).message}`, 'error'); return false; }
  };
  return { custom, save };
}

/** What one model can do. */
function Abilities({ m, onChange }: { m: CustomModel; onChange: (m: CustomModel) => void }) {
  const flag = (key: 'uncensored' | 'tools' | 'vision' | 'streaming', label: string) => (
    <label className="custom-flag"><input type="checkbox" checked={m[key]} onChange={(e) => onChange({ ...m, [key]: e.target.checked })} />{label}</label>
  );
  return (
    <div className="custom-abilities">
      {flag('uncensored', 'Uncensored')}{flag('tools', 'Tools')}{flag('vision', 'Images')}{flag('streaming', 'Streaming')}
      <label className="custom-flag">Context<input type="number" min={1} step={1} inputMode="numeric" placeholder="Unknown" value={m.context || ''} onChange={(e) => { const { context: _, ...rest } = m, n = Math.round(Number(e.target.value)); onChange(n > 0 ? { ...rest, context: n } : rest); }} /></label>
    </div>
  );
}

function AddModel({ onAdd, placeholder, valid = validModelName }: { onAdd: (id: string) => void; placeholder: string; valid?: (id: string) => boolean }) {
  const [id, setId] = useState('');
  const add = () => { const name = id.trim(); if (!valid(name)) return; onAdd(name); setId(''); };
  return (
    <div className="custom-add">
      <input type="text" aria-label="Model ID" placeholder={placeholder} autoCapitalize="none" autoComplete="off" spellCheck={false} value={id} onChange={(e) => setId(e.target.value)} onKeyDown={(e) => { if (e.key === 'Enter') { e.preventDefault(); add(); } }} />
      <button type="button" className="btn small" disabled={!valid(id.trim())} onClick={add}>Add</button>
    </div>
  );
}

function Endpoint({ saved, onSave, onRemove, onCancel }: { saved?: CustomEndpoint; onSave: (e: CustomEndpoint) => Promise<boolean>; onRemove?: () => void; onCancel?: () => void }) {
  const [draft, setDraft] = useState<CustomEndpoint>(() => saved || { id: newEndpointId(), name: '', baseUrl: '', key: '', models: [] });
  // Everything the last test found, with the models you had before it.
  const [found, setFound] = useState<CustomModel[]>(draft.models);
  const [busy, setBusy] = useState<'test' | 'save' | null>(null);
  const [result, setResult] = useState<{ ok: boolean; text: string } | null>(null);
  const testing = useRef<AbortController | null>(null);
  useEffect(() => () => testing.current?.abort(), []);
  const changed = JSON.stringify(draft) !== JSON.stringify(saved);
  const used = (id: string) => draft.models.some((m) => m.id === id);
  const edit = (m: CustomModel) => { setFound((f) => f.map((x) => (x.id === m.id ? m : x))); setDraft((d) => ({ ...d, models: d.models.map((x) => (x.id === m.id ? m : x)) })); };
  const label = draft.name.trim() || 'New endpoint';

  const test = async () => {
    const control = new AbortController();
    testing.current = control;
    setBusy('test'); setResult(null);
    try {
      const models = (await testEndpoint({ ...draft, name: draft.name.trim() || 'This server', key: draft.key.trim() }, control.signal)) as CustomModel[];
      if (control.signal.aborted) return;
      // What you set by hand stays; only new models take what the test found.
      const fresh = models.filter((m) => !found.some((x) => x.id === m.id));
      setFound([...found, ...fresh]);
      if (!draft.models.length && models.length <= 5) setDraft((d) => ({ ...d, models: fresh }));
      setResult({ ok: true, text: `Connected, ${models.length} ${models.length === 1 ? 'model' : 'models'}` });
    } catch (e) {
      if (!control.signal.aborted) setResult({ ok: false, text: (e as Error).message });
    } finally { if (!control.signal.aborted) setBusy(null); }
  };
  const save = async () => {
    let baseUrl: string;
    try { baseUrl = endpointAddress(draft.baseUrl); } catch (e) { setResult({ ok: false, text: (e as Error).message }); return; }
    const next = { ...draft, baseUrl, key: draft.key.trim(), name: draft.name.trim() || new URL(baseUrl).hostname };
    setBusy('save');
    if (await onSave(next)) setDraft(next);
    setBusy(null);
  };

  return (
    <div className="provider-connection-body custom-endpoint" role="group" aria-label={label}>
      <label className="provider-field"><span>Base URL</span><input type="url" autoCapitalize="none" autoComplete="off" spellCheck={false} placeholder="https://my-tunnel.trycloudflare.com" value={draft.baseUrl} onChange={(e) => { setDraft({ ...draft, baseUrl: e.target.value }); setResult(null); }} /></label>
      <label className="provider-field"><span>Name</span><input type="text" autoComplete="off" placeholder="Kaggle" value={draft.name} onChange={(e) => setDraft({ ...draft, name: e.target.value })} /></label>
      <label className="provider-field"><span>API key (optional)</span><input type="password" autoComplete="off" autoCapitalize="none" spellCheck={false} value={draft.key} onChange={(e) => setDraft({ ...draft, key: e.target.value })} /></label>
      <div className="custom-test">
        <button type="button" className="btn small" disabled={!draft.baseUrl.trim() || busy !== null} onClick={() => void test()}>{busy === 'test' && <Loader2 size={14} className="spin" />}Test connection</button>
        <span role="status" className={result?.ok ? 'custom-ok' : 'error-text'}>{result?.ok && <Check size={14} aria-hidden="true" />}{result?.text}</span>
      </div>
      <ul className="custom-models" aria-label={`Models on ${label}`}>
        {found.map((m) => (
          <li key={m.id}>
            <label className="custom-flag"><input type="checkbox" checked={used(m.id)} onChange={(e) => setDraft((d) => ({ ...d, models: e.target.checked ? [...d.models, m] : d.models.filter((x) => x.id !== m.id) }))} /><code>{m.id}</code></label>
            {used(m.id) && <Abilities m={m} onChange={edit} />}
          </li>
        ))}
      </ul>
      <AddModel placeholder="Add a model ID" onAdd={(id) => { if (found.some((m) => m.id === id)) return; const m = newModel(id); setFound([...found, m]); setDraft((d) => ({ ...d, models: [...d.models, m] })); }} />
      <div className="custom-actions">
        {onRemove && <button type="button" className="btn ghost small" onClick={onRemove}>Remove</button>}
        {onCancel && <button type="button" className="btn ghost small" onClick={onCancel}>Cancel</button>}
        <button type="button" className="btn primary" disabled={!changed || !draft.baseUrl.trim() || busy !== null} onClick={() => void save()}>{busy === 'save' && <Loader2 size={14} className="spin" />}Save endpoint</button>
      </div>
    </div>
  );
}

/** Your own servers, each one's address first: a notebook's changes every session. */
export function CustomEndpoints() {
  const { custom, save } = useCustom();
  const [adding, setAdding] = useState(false);
  const put = (e: CustomEndpoint) => save({ ...custom, endpoints: custom.endpoints.some((x) => x.id === e.id) ? custom.endpoints.map((x) => (x.id === e.id ? e : x)) : [...custom.endpoints, e] });
  return (
    <section className="custom-endpoints" aria-labelledby="custom-endpoints-title">
      <div className="custom-head">
        <h3 id="custom-endpoints-title">Custom endpoints</h3>
        {!adding && <button type="button" className="btn small" onClick={() => setAdding(true)}><Plus size={14} aria-hidden="true" />Add an endpoint</button>}
      </div>
      {!custom.endpoints.length && !adding && <p className="muted small">Ollama, LM Studio, vLLM or any server that speaks the OpenAI format.</p>}
      {(custom.endpoints.length > 0 || adding) && <div className="settings-card">
        {custom.endpoints.map((e) => (
          <details key={e.id} className="provider-connection">
            <summary><span className="provider-name">{e.name}</span><span className="muted small">{e.models.length} {e.models.length === 1 ? 'model' : 'models'}</span><ChevronDown size={16} aria-hidden="true" /></summary>
            {/* A change from another device replaces the form. */}
            <Endpoint key={JSON.stringify(e)} saved={e} onSave={put} onRemove={() => { if (confirm(`Remove ${e.name}? Its address, key and models are removed on every device. Your chats stay.`)) void save({ ...custom, endpoints: custom.endpoints.filter((x) => x.id !== e.id) }); }} />
          </details>
        ))}
        {adding && <div className="provider-connection"><Endpoint onCancel={() => setAdding(false)} onSave={async (e) => { const ok = await put(e); if (ok) setAdding(false); return ok; }} /></div>}
      </div>}
    </section>
  );
}

/** OpenRouter lists only its free models here; any other one is added by its ID. */
export function OpenRouterModels() {
  const { custom, save } = useCustom();
  const connected = useStore((s) => Boolean(s.keys.openrouter?.trim()));
  const added = custom.models.filter((m) => m.provider === 'openrouter' && !m.mark);
  if (!connected) return null;
  const others = (id: string) => custom.models.filter((m) => m.provider !== 'openrouter' || m.id !== id);
  return (
    <section className="custom-endpoints" aria-labelledby="openrouter-models-title">
      <div className="custom-head"><h3 id="openrouter-models-title">OpenRouter models by ID</h3></div>
      <ul className="custom-models">
        {added.map((m) => (
          <li key={m.id}>
            <div className="custom-row"><code>{m.id}</code><button type="button" className="icon-btn sm" aria-label={`Remove ${m.id}`} onClick={() => void save({ ...custom, models: others(m.id) })}><X size={14} /></button></div>
            <Abilities m={m} onChange={(next) => void save({ ...custom, models: custom.models.map((x) => (x === m ? { ...next, provider: 'openrouter' } : x)) })} />
          </li>
        ))}
      </ul>
      <AddModel placeholder="author/model" valid={(id) => validModelName(id) && id.includes('/')} onAdd={(id) => void save({ ...custom, models: [...others(id), { provider: 'openrouter', ...newModel(id, /dolphin|uncensored|abliterat|heretic|venice-edition/i.test(id)) }] })} />
      <p className="muted small">Unless its ID ends in :free, a model added here uses your OpenRouter credit.</p>
    </section>
  );
}

/** Marks a listed model as uncensored, or clears it. */
export function UncensoredToggle({ id }: { id: string }) {
  const { custom, save } = useCustom();
  const model = useStore((s) => s.catalog?.models.find((m) => m.id === id));
  if (!model) return null;
  const toggle = () => {
    const uncensored = !model.uncensored;
    if (model.provider === 'custom') {
      const [endpoint, ...rest] = model.name.split('/'), name = rest.join('/');
      return save({ ...custom, endpoints: custom.endpoints.map((e) => (e.id !== endpoint ? e : { ...e, models: e.models.map((m) => (m.id === name ? { ...m, uncensored } : m)) })) });
    }
    const provider = id.split(':')[0], at = custom.models.find((m) => m.provider === provider && m.id === model.name);
    const next = at ? { ...at, uncensored } : { provider, mark: true, ...newModel(model.name, uncensored) };
    return save({ ...custom, models: [...custom.models.filter((m) => m !== at), next] });
  };
  return <button type="button" className="rc-link" onClick={() => void toggle()}>{model.uncensored ? 'Not uncensored' : 'Mark as uncensored'}</button>;
}
