import { Check, ExternalLink, Loader2 } from 'lucide-react';
import { useState } from 'react';
import { searchWeb } from '../lib/web-search';
import { useStore } from '../store';

/** The web search key (Tavily), tried with one search when it's saved. */
export default function SearchKey() {
  const saved = useStore((s) => s.keys.tavily) || '';
  const [key, setKey] = useState(saved);
  const [busy, setBusy] = useState(false);
  const [problem, setProblem] = useState('');
  const store = async (tavily: string) => { const { keys, saveApiKeys } = useStore.getState(); await saveApiKeys({ ...keys, tavily }); };
  const save = async () => {
    setBusy(true); setProblem('');
    try {
      const next = key.trim();
      if (next) await searchWeb('Tavily', next, new AbortController().signal).catch((e) => { if (!/used up/.test((e as Error).message)) throw e; });
      await store(next);
    } catch (e) { setProblem((e as Error).message); } finally { setBusy(false); }
  };
  return (
    <section className="custom-endpoints" aria-labelledby="search-key-title">
      <div className="custom-head"><h3 id="search-key-title">Web search</h3>{saved && <span className="custom-test"><span className="custom-ok"><Check size={14} aria-hidden="true" /> On</span></span>}</div>
      <p className="muted small">Lets every model search the web. 1,000 free searches a month, no card. <a className="link-btn small inline" href="https://app.tavily.com" target="_blank" rel="noopener noreferrer">Get a free Tavily key <ExternalLink size={12} /></a></p>
      <div className="custom-add">
        <input type="password" aria-label="Tavily API key" placeholder="tvly-…" autoComplete="off" autoCapitalize="none" spellCheck={false} value={key} onChange={(e) => { setKey(e.target.value); setProblem(''); }} />
        <button type="button" className="btn small" disabled={busy || key.trim() === saved} onClick={() => void save()}>{busy && <Loader2 size={14} className="spin" />}{key.trim() || !saved ? 'Connect' : 'Remove'}</button>
      </div>
      {problem && <p className="error-text" role="alert">{problem}</p>}
    </section>
  );
}
