// Web search with your own free Tavily key, for every model: Google's free plan doesn't include search with its
// current ones. Only the search words are sent. The iPhone does the same (ios/LumenCore/.../WebSearch.swift).
import type { Source } from '../types';

export interface WebResult { source: Source; text: string }
export class WebSearchError extends Error {}

/** `thorough` reads more of each page, for research, and counts as two searches. */
export async function searchWeb(query: string, key: string, signal: AbortSignal, thorough = false): Promise<WebResult[]> {
  let res: Response;
  try {
    res = await fetch('https://api.tavily.com/search', {
      method: 'POST', credentials: 'omit', redirect: 'error', referrerPolicy: 'no-referrer', signal: AbortSignal.any([signal, AbortSignal.timeout(25_000)]),
      headers: { authorization: `Bearer ${key}`, 'content-type': 'application/json' },
      body: JSON.stringify({ query: query.slice(0, 380), search_depth: thorough ? 'advanced' : 'basic', max_results: thorough ? 5 : 6, chunks_per_source: 3, include_answer: false, include_images: false, include_raw_content: false }),
    });
  } catch (error) {
    if (signal.aborted) throw error;
    throw new WebSearchError('Tavily couldn’t be reached. Try again in a moment.');
  }
  if (res.status === 401 || res.status === 403) throw new WebSearchError('Tavily didn’t accept this key. Check that it’s complete.');
  if (res.status === 432 || res.status === 433) throw new WebSearchError('This month’s free Tavily searches are used up. They come back on the 1st.');
  if (!res.ok) throw new WebSearchError('Tavily couldn’t be reached. Try again in a moment.');
  const json = await res.json().catch(() => null) as { results?: { title?: unknown; url?: unknown; content?: unknown }[] } | null;
  return (Array.isArray(json?.results) ? json.results : []).flatMap((r) => {
    const url = typeof r?.url === 'string' && /^https?:\/\//.test(r.url) && r.url.length <= 2048 ? r.url : '', text = typeof r?.content === 'string' ? r.content.trim().slice(0, 4000) : '';
    return url && text ? [{ source: { title: (typeof r.title === 'string' && r.title.trim().slice(0, 200)) || url, url }, text }] : [];
  });
}

/** The message itself, with the question before it when it only makes sense after that one ("and tomorrow?"). */
export function searchQuery(text: string, previous = '') {
  const tidy = (t: string) => t.replace(/\s+/g, ' ').trim();
  const now = tidy(text), before = tidy(previous);
  return (now.length < 40 && before ? `${before.slice(0, 200)} ${now}` : now).slice(0, 380);
}

export const searchNotes = (results: WebResult[]) => results.map((r) => `From ${r.source.title} (${r.source.url})\n${r.text}`).join('\n\n');
