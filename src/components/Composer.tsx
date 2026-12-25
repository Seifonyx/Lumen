import { useAttachmentMotion } from '../lib/attachment-motion';
import { openImage } from './ImageViewer';
import { exitGhost, liftWelcome, noteSend, sendRipple } from '../lib/motion';
import { haptic } from '../lib/haptics';
import { playSend } from '../lib/sounds';
import { isTemporaryChat } from '../lib/temporary-chat';
import ChecksBar from './ChecksBar';
import { AudioLines, Image as ImageIcon, ListChecks, FileCode2, FolderKanban, GitBranch, Globe, ShieldCheck, ArrowUp, FileText, Loader2, Mic, Paperclip, Plus, Square, Telescope, X } from 'lucide-react';
import { lazy, Suspense, useCallback, useEffect, useLayoutEffect, useRef, useState, type ReactNode } from 'react';
import { ACCEPT, readAttachment } from '../lib/files/read';
import { canListen, canSpeak, listen, unlockSpeech } from '../lib/speech';
import { formatBytes, isTouch } from '../lib/util';
import { formatUntil, remaining } from '../lib/usage';
import { modelInfo, modelLabel, useStore } from '../store';
import type { Attachment } from '../types';
import { scan, type Finding } from '../lib/privacy';
import PrivacyCheck from './PrivacyCheck';
import AttachSheet from './AttachSheet';
import CompareModelsModal from './CompareModelsModal';
import { COMPARE_FROM, compareSource } from '../lib/answer-details';
import { isEditableOffice, saveOriginal } from '../lib/office/originals';
const VoiceMode = lazy(() => import('./VoiceMode'));
import { ANALYSIS_TEMPLATES } from '../lib/analysis';
import { toolModel } from '../lib/ai/tool-inputs.js';
import { db } from '../lib/db';
import { CANVAS_COMPOSER, useScreenBackLayer, navigateBack, replaceScreen, navigateScreen } from '../lib/canvas-presentation';
import { useCanvasComposer } from './ComposerCanvas';
import { useUpdateHold } from '../lib/update-hold';

/** Compare with… under a reply: the question it answers, from that chat and account. */
interface CompareSeed { chatId: string; account?: string; questionId: string; prompt: string; files: Attachment[]; model?: string }

interface Pending {
  key: string;
  name: string;
  file?: Attachment;
}

const getComposerScope = () => { const state=useStore.getState(); return JSON.stringify([state.user?.uid, state.currentId]); };
const PREFILL = 'mr:prefill';
export const prefillComposer = (text: string) => window.dispatchEvent(new CustomEvent(PREFILL, { detail: text }));
export const insertPrompt = (text: string) => window.dispatchEvent(new CustomEvent(PREFILL, { detail: { text, append: true } }));
export const prepareTool = (text: string, files: Attachment[] = [], codeExecution = false) => window.dispatchEvent(new CustomEvent(PREFILL, { detail: { text, append: true, files, codeExecution } }));

/** Canonical picker/meter slots; draft, attachments and dispatch remain owned here. */
export interface ComposerProps {
  model: string;
  meter?: ReactNode;
  modelPicker?: ReactNode;
}

export default function Composer({ model, meter, modelPicker }: ComposerProps) {
  const send = useStore((s) => s.send);
  const runComparison = useStore((s) => s.runComparison);
  const stop = useStore((s) => s.stop);
  const toast = useStore((s) => s.toast);
  const runningTask = useStore(s => s.tasks.find(task => task.id === s.runningTaskId));
  const streaming = useStore((s) => s.streamingChatId !== null || s.compactingChatId !== null || s.comparing || s.canvasEditingChatId !== null);
  const compact = useStore((s) => s.compact);
  const addMemory = useStore((s) => s.addMemory);
  const setUi = useStore((s) => s.setUi);
  const settings = useStore((s) => s.settings);
  const ownSearch = useStore((s) => Boolean(s.keys.tavily));
  const catalog = useStore((s) => s.catalog);
  const updateSettings = useStore((s) => s.updateSettings);
  const currentId = useStore((s) => s.currentId);
  const chat = useStore((s) => s.chats.find((c) => c.id === s.currentId));
  const activeProjectId = useStore((s) => s.activeProjectId);
  const project = settings.projects?.find((p) => p.id === (chat ? chat.projectId : activeProjectId));
  const projectFiles = project?.files || [];
  const setContext = useStore((s) => s.setContext);
  const info = modelInfo(catalog, model);
  const usage = useStore((s) => s.usage);
  const blockedUntil = (() => {
    const u = usage?.models[model];
    if (u?.blockedUntil && u.blockedUntil > Date.now()) return u.blockedUntil;
    const freeOR = model.startsWith('openrouter:') && model.endsWith(':free');
    return freeOR && usage?.openrouter.limit && usage.openrouter.used >= usage.openrouter.limit ? usage.openrouter.resetAt : null;
  })();
  const left = remaining(usage, model);
  const usageWarning = model === 'auto'
    ? ''
    : blockedUntil
    ? `${modelLabel(catalog, model)} reached its limit — back ${formatUntil(blockedUntil)}.${settings.autoSwitch ? ' Your next message will use another model.' : ''}`
    : left !== null && left <= 3
      ? `${modelLabel(catalog, model)}: ${left} message${left === 1 ? '' : 's'} left today.`
      : '';

  const [text, setText] = useState('');
  const [pending, setPending] = useState<Pending[]>([]);
  const attachments = useRef<HTMLDivElement>(null);
  const attachmentScope = getComposerScope();
  const pendingScope = useRef(attachmentScope);
  // Selected files stay with their composer while a feature temporarily opens a different chat.
  // Memory only; clear across accounts and never retain a departed incognito session.
  const pendingDrafts = useRef(new Map<string, Pending[]>());
  const pendingOwner = useRef(useStore.getState().user?.uid);
  const pendingPrivate = useRef(isTemporaryChat(chat));
  const visiblePending = pendingScope.current === attachmentScope ? pending : [];
  useAttachmentMotion(attachments, visiblePending.map(p => `${p.key}:${Boolean(p.file)}`).join('|'), attachmentScope);
  const [codeExecution, setCodeExecution] = useState(false);
  const [deepResearch, setDeepResearch] = useState(false);
  const [listening, setListening] = useState(false);
  const [interim, setInterim] = useState('');
  const [dragging, setDragging] = useState(false);
  const [check, setCheck] = useState<{ findings: Finding[]; unchecked: number; compareModels?: string[]; seed?: CompareSeed } | null>(null);
  const [compareOpen, setCompareOpen] = useState(false);
  // Compare with… under a reply: that reply's own question, kept apart from the text and files in this box.
  const [seed, setSeed] = useState<CompareSeed | null>(null);
  if (CANVAS_COMPOSER) useScreenBackLayer!(compareOpen, () => setCompareOpen(false), () => setCompareOpen(true), 'comparison-setup');
  const [voiceOpen, setVoiceOpen] = useState(false);
  const [imageMode, setImageMode] = useState(false);
  const input = useRef<HTMLTextAreaElement>(null);
  const photoInput = useRef<HTMLInputElement>(null);
  const cameraInput = useRef<HTMLInputElement>(null);
  const temporaryRef=useRef(false);temporaryRef.current=isTemporaryChat(chat);
  const [projectMenu,setProjectMenu]=useState(false);
  const fileInput = useRef<HTMLInputElement>(null);
  const stopListening = useRef<(() => void) | null>(null);
  const baseText = useRef('');
  const [sheet, setSheet] = useState(false);
  const [sheetAnchor, setSheetAnchor] = useState<{ left: number; bottom?: number; top?: number } | undefined>();
  const touch = isTouch();

  // Unsent text is kept per chat, so it survives switching chats, a reload, or the phone closing the page in the background.
  const accountId = useStore(state => state.user?.uid);
  useEffect(() => {
    const open = (event: Event) => {
      const { chatId, messageId } = (event as CustomEvent<{ chatId: string; messageId: string }>).detail;
      const state = useStore.getState(), chat = state.chats.find((c) => c.id === chatId);
      if (!chat || state.currentId !== chatId) return;
      const source = compareSource(chat, messageId);
      if (!source.ok) { state.toast(source.reason, 'error'); return; }
      setSeed({ chatId, account: state.user?.uid, questionId: source.question.id, prompt: source.prompt, files: source.files, model: chat.messages.find((m) => m.id === messageId)?.model });
      setCompareOpen(true);
    };
    window.addEventListener(COMPARE_FROM, open);
    return () => window.removeEventListener(COMPARE_FROM, open);
  }, []);
  // Another chat or account: that question doesn't belong here any more. Closing Compare, however it closes, forgets it.
  useEffect(() => {
    if (seed && (seed.chatId !== currentId || seed.account !== accountId)) setCompareOpen(false);
  }, [currentId, accountId]); // eslint-disable-line react-hooks/exhaustive-deps
  useEffect(() => { if (!compareOpen) setSeed(null); }, [compareOpen]);
  const draftKey = `mr.draft.${accountId}.${currentId ?? 'new'}`;
  const draftKeyRef = useRef(draftKey);
  const saveDraft = useCallback((value: string) => {
    if(temporaryRef.current)return;
    try {
      if (value) localStorage.setItem(draftKeyRef.current, value);
      else localStorage.removeItem(draftKeyRef.current);
    } catch {
      // Storage unavailable: the draft just isn't kept.
    }
  }, []);
  const clearText = () => {
    setText('');
    setInterim('');
    saveDraft('');
    // Sending (or a command) from the writing sheet returns to the conversation.
    if (CANVAS_COMPOSER) canvas!.collapse();
  };
  // Restore the new chat's draft before it can receive input. A deferred effect
  // can overwrite the first keystrokes after a fast chat switch.
  useLayoutEffect(() => {
    draftKeyRef.current = draftKey;
    const nextScope = getComposerScope();
    if (CANVAS_COMPOSER) {
      if (pendingOwner.current !== accountId) pendingDrafts.current.clear();
      else if (!pendingPrivate.current) pendingDrafts.current.set(pendingScope.current, pending);
      else pendingDrafts.current.delete(pendingScope.current);
      setPending(temporaryRef.current ? [] : pendingDrafts.current.get(nextScope) || []);
    } else setPending([]);
    pendingOwner.current = accountId;
    pendingPrivate.current = temporaryRef.current;
    pendingScope.current = nextScope;
    setInterim('');stopListening.current?.();setListening(false);
    if(temporaryRef.current){setText('');return;}
    try {
      let value = localStorage.getItem(draftKey);
      if (value === null && accountId && db.legacyOwner === accountId) {
        const oldKey = `mr.draft.${currentId ?? 'new'}`;
        value = localStorage.getItem(oldKey);
        if (value !== null) { localStorage.setItem(draftKey, value); localStorage.removeItem(oldKey); }
      }
      setText(value ?? '');
    } catch {
      // Storage unavailable.
    }
  }, [draftKey, accountId, currentId]);

  const autosize = useCallback(() => {
    const el = input.current;
    if (!el) return;
    el.style.height = 'auto';
    el.style.height = `${Math.min(el.scrollHeight, window.innerHeight * 0.4)}px`;
  }, []);

  useEffect(autosize, [text, interim, autosize]);
  // An update waits while something here would be lost by a reload: attached files (kept in memory, for this chat and
  // any other with files waiting), dictation, or an incognito message (never saved). A typed draft is saved as it is.
  useUpdateHold(() => {
    if (listening || interim) return 'Available once dictation stops.';
    let files = pending.length;
    for (const [scope, list] of pendingDrafts.current) if (scope !== pendingScope.current) files += list.length;
    if (files) return 'Send or remove the attached files first.';
    if (temporaryRef.current && text.trim()) return 'Send or clear your incognito message first.';
    return null;
  });
  // CP02 Canvas presentation: off (folded away) in the ordinary build, so the hook order is fixed per build.
  // Where it adds a piece, the ternaries below keep the ordinary branch's JSX unchanged.
  const canvas = CANVAS_COMPOSER ? useCanvasComposer({ input, scope: attachmentScope, value: interim || text, attachments: visiblePending.length, title: chat?.title, autosize,
    context: { search: Boolean(settings.webSearch && (!info || info.search)), project: project && !chat?.messages.length ? project : null, turnOffSearch: () => updateSettings({ webSearch: false }), leaveProject: () => useStore.getState().setComposerProject(null) } }) : null;

  useEffect(() => {
    if (!isTouch()) input.current?.focus();
  }, [currentId]);

  // Canvas phones: + while typing lets the keyboard go first and raises the sheet once it has (or after 450 ms), so the
  // keyboard, the message box and the sheet never share the screen. The draft stays as it is.
  // Whether the message box had focus when + was pressed (the press itself may move focus before the click).
  const typingAtPress = useRef(false);
  const openAddSheet = () => {
    const el = input.current, root = document.documentElement;
    const typing = typingAtPress.current || document.activeElement === el;
    typingAtPress.current = false;
    if (!el || !typing || !root.classList.contains('kb-open')) { setSheet(true); return; }
    let opened = false;
    const open = () => { if (opened) return; opened = true; watch.disconnect(); clearTimeout(timer); setSheet(true); };
    const watch = new MutationObserver(() => { if (!root.classList.contains('kb-open')) open(); });
    watch.observe(root, { attributes: true, attributeFilter: ['class'] });
    const timer = setTimeout(open, 450);
    el.blur();
  };

  // Tools share the composer's existing setup and draft instead of sending on launch.
  useEffect(() => {
    const onMode = (e: Event) => {
      const mode = (e as CustomEvent<string>).detail;
      if (mode === 'research') { setDeepResearch(true); setImageMode(false); }
      else if (mode === 'image') { setImageMode(true); setDeepResearch(false); }
      else if (mode === 'attach') { setSheet(true); return; } // the + menu, to add photos or files
      else if (mode === 'compare') { setCompareOpen(true); return; }
      requestAnimationFrame(() => input.current?.focus());
    };
    window.addEventListener('mr:composer-mode', onMode);
    return () => window.removeEventListener('mr:composer-mode', onMode);
  }, []);

  useEffect(() => {
    const onPrefill = (e: Event) => {
      const detail = (e as CustomEvent<string | { text: string; append: boolean; files?: Attachment[]; codeExecution?: boolean }>).detail;
      const current = input.current?.value || '';
      const prefill = typeof detail === 'string' ? detail : !detail.text && detail.files?.length ? current : `${detail.append && current ? current + '\n\n' : ''}${detail.text}`;
      setText(prefill);
      saveDraft(prefill);
      if (typeof detail !== 'string') {
        if (detail.files?.length) setPending(previous => [...previous.filter(item=>!detail.files!.some(file=>file.id===item.file?.id)&&(!detail.files!.some(file=>file.knowledgeSources?.length)||!item.file?.knowledgeSources?.length)), ...detail.files!.map(file => ({ key: file.id, name: file.name, file }))]);
        if (detail.codeExecution) setCodeExecution(true);
      }
      requestAnimationFrame(() => {
        const el = input.current;
        if (!el) return;
        el.focus();
        el.setSelectionRange(el.value.length, el.value.length);
      });
    };
    window.addEventListener(PREFILL, onPrefill);
    return () => window.removeEventListener(PREFILL, onPrefill);
  }, []);

  useEffect(() => { setCodeExecution(false); setCheck(null); setCompareOpen(false); setProjectMenu(false); }, [currentId]);
  useEffect(() => { setCodeExecution(false); if (!CANVAS_COMPOSER) setPending([]); setCheck(null); setCompareOpen(false); }, [accountId]);
  const speechGeneration = useRef(0);
  useEffect(() => () => { speechGeneration.current++; stopListening.current?.(); }, []);

  const addFiles = useCallback(
    async (files: File[]) => {
      const owner = getComposerScope();
      const account = useStore.getState().user?.uid;
      const privateOwner = isTemporaryChat(useStore.getState().chats.find(chat => chat.id === useStore.getState().currentId));
      const selected = files.map(file => ({ file, key: `${file.name}-${file.size}-${Math.random()}`, name: file.name }));
      setPending(previous => [...previous, ...selected.map(({ key, name }) => ({ key, name }))]);
      const update = (change: (items: Pending[]) => Pending[]) => {
        if (useStore.getState().user?.uid !== account) return;
        if (owner === getComposerScope()) setPending(change);
        else if (CANVAS_COMPOSER && !privateOwner && pendingDrafts.current.has(owner)) pendingDrafts.current.set(owner, change(pendingDrafts.current.get(owner)!));
      };
      for (const { file, key } of selected) {
        if (useStore.getState().user?.uid !== account || (owner !== getComposerScope() && (!CANVAS_COMPOSER || privateOwner || !pendingDrafts.current.has(owner)))) return;
        try {
          const att = await readAttachment(file);
          if (useStore.getState().user?.uid !== account || (owner !== getComposerScope() && (!CANVAS_COMPOSER || privateOwner || !pendingDrafts.current.has(owner)))) return;
          // Keep the original Word/Excel file on this device so a reply can edit it in place.
          if (!privateOwner && isEditableOffice(file.name)) void saveOriginal(account, att.id, file);
          update((p) => p.map((x) => (x.key === key ? { ...x, file: att } : x)));
        } catch (e) {
          if (useStore.getState().user?.uid !== account || (owner !== getComposerScope() && (!CANVAS_COMPOSER || privateOwner || !pendingDrafts.current.has(owner)))) return;
          update((p) => p.filter((x) => x.key !== key));
          toast((e as Error).message, 'error');
        }
      }
    },
    [toast],
  );

  // Drag & drop anywhere in the window.
  useEffect(() => {
    let depth = 0;
    const hasFiles = (e: DragEvent) => [...(e.dataTransfer?.types || [])].includes('Files');
    const enter = (e: DragEvent) => {
      if (!hasFiles(e)) return;
      depth++;
      setDragging(true);
    };
    const leave = (e: DragEvent) => {
      if (!hasFiles(e)) return;
      depth = Math.max(0, depth - 1);
      if (!depth) setDragging(false);
    };
    const over = (e: DragEvent) => hasFiles(e) && e.preventDefault();
    const drop = (e: DragEvent) => {
      if (!hasFiles(e)) return;
      e.preventDefault();
      depth = 0;
      setDragging(false);
      void addFiles([...(e.dataTransfer?.files || [])]);
    };
    window.addEventListener('dragenter', enter);
    window.addEventListener('dragleave', leave);
    window.addEventListener('dragover', over);
    window.addEventListener('drop', drop);
    return () => {
      window.removeEventListener('dragenter', enter);
      window.removeEventListener('dragleave', leave);
      window.removeEventListener('dragover', over);
      window.removeEventListener('drop', drop);
    };
  }, [addFiles]);

  const ready = pending.every((p) => p.file);
  const canSend = !streaming && ready && (text.trim() || pending.length > 0);

  const ensureOnline = () => {
    if (navigator.onLine) return true;
    toast("You're offline — your message is kept here; send it when you're back online.");
    return false;
  };

  const submit = () => {
    if (streaming) {
      stop();
      return;
    }
    if (!canSend) return;
    stopListening.current?.();
    // Commands, like in Claude Code.
    if (/^\/compact\s*$/i.test(text.trim()) && !pending.length) {
      clearText();
      void compact();
      return;
    }
    const remember = /^\/remember\s+([\s\S]+)$/i.exec(text.trim());
    if (remember && !pending.length) {
      clearText();
      void addMemory(remember[1]);
      return;
    }
    const researchCmd = /^\/research\s+([\s\S]+)$/i.exec(text.trim());
    if (researchCmd && !pending.length) {
      if (!ensureOnline()) return;
      if (!settings.enabledModels.some(toolModel)) { toast('Deep research searches with Gemini. Enable a Gemini model in Settings → Models first.', 'error'); return; }
      liftWelcome(); noteSend(input.current); sendRipple(); haptic(); playSend();
      clearText();
      setDeepResearch(false);
      void send(researchCmd[1].trim(), [], { deepResearch: true });
      return;
    }
    if (/^\/memory\s*$/i.test(text.trim())) {
      clearText();
      setUi({ settingsOpen: true, settingsTab: 'memory' });
      return;
    }
    if (!ensureOnline()) return;
    // Create image: the description goes to the image model (details masked by the privacy shield).
    if (imageMode) {
      const prompt = text.trim();
      clearText();
      setImageMode(false);
      void useStore.getState().createImage(prompt);
      return;
    }
    const files = pending.map((p) => p.file!);
    // Privacy shield ("Ask me"): show what was found before anything is sent.
    if (settings.privacyShield && settings.privacyMode === 'ask') {
      const findings = [...scan(text), ...files.flatMap((f) => (f.text ? scan(f.text) : [])), ...scan(project?.instructions || ''), ...projectFiles.flatMap((f) => (f.text ? scan(f.text) : []))];
      if (findings.length) {
        setCheck({ findings, unchecked: files.filter((f) => !f.text).length });
        return;
      }
    }
    dispatch();
  };

  const dispatch = (opts?: { privacy?: 'asIs' }) => {
    if (!ensureOnline()) return;
    if (check?.seed && check.compareModels) { runSeed(check.seed, check.compareModels, opts); setCheck(null); return; }
    if ((codeExecution || deepResearch || pending.some(p => p.file?.videoUri)) && !settings.enabledModels.some(toolModel)) { toast(deepResearch ? 'Deep research searches with Gemini. Enable a Gemini model in Settings → Models first.' : 'Enable a Gemini model in Settings → Models first.', 'error'); return; }
    const compareWith = check?.compareModels;
    setCheck(null);
    const files = pending.map((p) => p.file!);
    const message = text.trim();
    if (!compareWith && message) { liftWelcome(); noteSend(input.current); sendRipple(); haptic(); playSend(); }
    clearText();
    if (compareWith) void runComparison(message, files, compareWith, opts);
    else void send(message, files, { ...opts, codeExecution, deepResearch: deepResearch && Boolean(message) });
    setPending([]);
    setCodeExecution(false);
    setDeepResearch(false);
  };

  // The reply's question goes out as it was asked, with the conversation up to it (not after it); the draft stays.
  const runSeed = (from: CompareSeed, models: string[], opts?: { privacy?: 'asIs' }) =>
    void runComparison(from.prompt.trim(), from.files, models, { ...opts, before: from.questionId });
  const compareSeed = (from: CompareSeed, models: string[]) => {
    const state = useStore.getState();
    if (streaming || !ensureOnline()) return;
    if (state.currentId !== from.chatId || state.user?.uid !== from.account) { toast('The conversation changed. Choose Compare with… again.', 'error'); return; }
    if (CANVAS_COMPOSER) replaceScreen!(() => { setCompareOpen(false); useStore.getState().setUi({page:null}); }); else setCompareOpen(false);
    if (settings.privacyShield && settings.privacyMode === 'ask') {
      const findings = [...scan(from.prompt), ...from.files.flatMap((f) => (f.text ? scan(f.text) : [])), ...scan(project?.instructions || ''), ...projectFiles.flatMap((f) => (f.text ? scan(f.text) : []))];
      if (findings.length) { setCheck({ findings, unchecked: from.files.filter((f) => !f.text).length, compareModels: models, seed: from }); return; }
    }
    runSeed(from, models);
  };
  const compare = (models: string[]) => {
    if (seed) { compareSeed(seed, models); return; }
    if (!canSend || codeExecution || pending.some(p => p.file?.videoUri)) return;
    if (!ensureOnline()) return;
    if (CANVAS_COMPOSER) replaceScreen!(() => { setCompareOpen(false); useStore.getState().setUi({page:null}); }); else setCompareOpen(false);
    const files = pending.map((p) => p.file!);
    if (settings.privacyShield && settings.privacyMode === 'ask') {
      const findings = [...scan(text), ...files.flatMap((f) => (f.text ? scan(f.text) : [])), ...scan(project?.instructions || ''), ...projectFiles.flatMap((f) => (f.text ? scan(f.text) : []))];
      if (findings.length) {
        setCheck({ findings, unchecked: files.filter((f) => !f.text).length, compareModels: models });
        return;
      }
    }
    dispatchCompare(models);
  };
  const dispatchCompare = (models: string[], opts?: { privacy?: 'asIs' }) => {
    if (!ensureOnline()) return;
    const files = pending.map((p) => p.file!);
    const message = text.trim();
    clearText();
    void runComparison(message, files, models, opts);
    setPending([]);
  };

  const toggleMic = () => {
    if (listening) {
      stopListening.current?.();
      return;
    }
    const owner=getComposerScope(), generation=++speechGeneration.current;
    baseText.current = text ? `${text.trimEnd()} ` : '';
    setListening(true);
    stopListening.current = listen(
      settings.voiceLang,
      (finalText, partial) => {
        if(owner!==getComposerScope() || generation!==speechGeneration.current)return;
        setText(baseText.current + finalText);
        saveDraft(baseText.current + finalText);
        setInterim(partial);
      },
      (error) => {
        if(owner!==getComposerScope() || generation!==speechGeneration.current)return;
        setListening(false);
        setInterim('');
        stopListening.current = null;
        if (error) toast(error, 'error');
      },
    );
  };

  const searchAvailable = !info || info.search;

  return (
    <div className="composer-wrap" {...(CANVAS_COMPOSER ? canvas!.wrap : undefined)}>
      {dragging && (
        <div className="drop-overlay">
          <Paperclip size={28} />
          <span>Drop files to attach</span>
        </div>
      )}
      {runningTask && <div className="task-running" role="status"><Loader2 size={15} /><span>Running {runningTask.name} · your draft stays here</span><button className="btn small" onClick={stop}>Stop task</button></div>}
      {usageWarning && (
        <div className={`usage-warning${blockedUntil ? ' blocked' : ''}`} role="status" dir="auto">
          {usageWarning}
        </div>
      )}
      <form
        className="composer"
        {...(CANVAS_COMPOSER ? canvas!.form : undefined)}
        onSubmit={(e) => {
          e.preventDefault();
          submit();
        }}
      >
        {CANVAS_COMPOSER ? <>{canvas!.head}{chat?.repo && <ChecksBar chat={chat} />}</> : chat?.repo && <ChecksBar chat={chat} />}
        {imageMode && <div className="repo-strip"><span className="ctx-chip image-chip"><ImageIcon size={13} /> Create image · describe it below<button type="button" className="icon-btn xs" aria-label="Stop creating an image" onClick={() => setImageMode(false)}><X size={12} /></button></span></div>}
        {deepResearch && <div className="repo-strip"><span className="ctx-chip research-chip"><Telescope size={13} /> Deep research · ask your question below<button type="button" className="icon-btn xs" aria-label="Turn off deep research" onClick={() => setDeepResearch(false)}><X size={12} /></button></span></div>}
        {CANVAS_COMPOSER ? <>{codeExecution && <div className="repo-strip"><span className="ctx-chip">Gemini calculation · runs on Google<button type="button" className="icon-btn xs" aria-label="Remove calculation tool" onClick={() => setCodeExecution(false)}><X size={12} /></button></span></div>}{canvas!.chips}</> : codeExecution && <div className="repo-strip"><span className="ctx-chip">Gemini calculation · runs on Google<button type="button" className="icon-btn xs" aria-label="Remove calculation tool" onClick={() => setCodeExecution(false)}><X size={12} /></button></span></div>}
        {chat?.repo && (
          <div className="repo-strip">
            <button type="button" className="repo-chip" onClick={() => setUi({ workspaceOpen: true })} title="Open the repository panel">
              <GitBranch size={13} /> <span className="repo-chip-name">{chat.repo.repo}</span> <span className="repo-chip-branch muted">· {chat.repo.branch}</span>
              {Object.keys(chat.changes || {}).length > 0 && <span className="badge">{Object.keys(chat.changes || {}).length}</span>}
            </button>
            <button type="button" className="btn ghost small plan-toggle" aria-pressed={Boolean(chat.codingPlanMode)} disabled={streaming} onClick={() => useStore.getState().setPlanMode(chat.id, !chat.codingPlanMode)} title="Plan changes before implementation"><ListChecks size={14} />Plan</button>
            {(chat.context || []).map((p) => (

              <span key={p} className="ctx-chip" title={p}>
                <FileCode2 size={12} /> <span className="ctx-chip-name">{p.split('/').pop()}</span>
                <button type="button" className="icon-btn xs" aria-label={`Remove ${p} from the chat`} onClick={() => setContext(chat.id, (chat.context || []).filter((x) => x !== p))}>
                  <X size={11} />
                </button>
              </span>
            ))}
          </div>
        )}
        <div key={attachmentScope} className={`attachments${visiblePending.length ? '' : ' attachments-empty'}`} ref={attachments}>
          {visiblePending.map((p) => (
            <div key={p.key} className={`attachment${p.file ? '' : ' loading'}`} data-attachment-key={p.key} title={p.name}>
              <button type="button" className="attachment-open" disabled={!p.file?.thumb && !p.file?.text} aria-label={`Preview ${p.name}`} onClick={e => {
                const f = p.file;
                if (f?.thumb) openImage({ src: f.data ? `data:${f.mime};base64,${f.data}` : f.thumb, alt: f.name, name: f.name, from: e.currentTarget.querySelector('img') });
                else if (f?.text) setUi({ preview: { name: /\.txt$/i.test(f.name) ? f.name : `${f.name}.txt`, content: f.text, from: e.currentTarget.closest<HTMLElement>('.attachment') } });
              }}>
                {p.file?.thumb ? <img src={p.file.thumb} alt="" /> : p.file ? <FileText size={18} /> : <Loader2 size={18} className="spin" />}
                <span className="att-meta">
                  <span className="att-name">{p.name}</span>
                  <span className="att-size">{p.file ? (p.file.kind === 'text' && !p.file.mime.startsWith('text') ? 'Converted to text' : formatBytes(p.file.size)) : 'Reading…'}</span>
                </span>
              </button>
              {p.file && (
                <button type="button" className="icon-btn xs" aria-label={`Remove ${p.name}`} onClick={e => { const chip = e.currentTarget.closest<HTMLElement>('.attachment'); if (chip) exitGhost(chip, 'pop'); setPending(x => x.filter(y => y.key !== p.key)); }}>
                  <X size={14} />
                </button>
              )}
            </div>
          ))}
        </div>
        <textarea
          id="message-input"
          aria-label="Message"
          ref={input}
          rows={1}
          dir="auto"
          {...(CANVAS_COMPOSER ? canvas!.textarea : undefined)}
          placeholder={listening ? 'Listening…' : deepResearch ? 'What should Lumen research?' : CANVAS_COMPOSER ? canvas!.placeholder : 'Message Lumen'}
          value={interim ? `${text}${text && !text.endsWith(' ') ? ' ' : ''}${interim}` : text}
          onChange={(e) => {
            setText(e.target.value);
            saveDraft(e.target.value);
            setInterim('');
          }}
          onKeyDown={(e) => {
            if (CANVAS_COMPOSER && canvas!.escape(e)) return;
            if (e.key === 'Enter' && !e.shiftKey && !e.nativeEvent.isComposing && settings.enterToSend && !isTouch()) {
              e.preventDefault();
              submit();
            }
          }}
          onPaste={(e) => {
            const files = [...(e.clipboardData?.files || [])];
            if (files.length) {
              e.preventDefault();
              void addFiles(files);
            }
          }}
          enterKeyHint={settings.enterToSend && !isTouch() ? 'send' : 'enter'}
        />
        <div className="composer-bar">
          <input ref={photoInput} type="file" multiple hidden accept="image/*" onChange={e=>{void addFiles([...(e.target.files||[])]);e.target.value='';}} />
          <input ref={cameraInput} type="file" hidden accept="image/*" capture="environment" onChange={e=>{void addFiles([...(e.target.files||[])]);e.target.value='';}} />
          <input ref={fileInput} type="file" multiple hidden accept={ACCEPT} onChange={(e) => { void addFiles([...(e.target.files || [])]); e.target.value = ''; }} />
          {touch ? (
            <>
              <button type="button" className={`tool-btn${chat?.repo ? ' on-repo' : ''}`} onPointerDownCapture={() => { typingAtPress.current = document.activeElement === input.current; }} onClick={CANVAS_COMPOSER ? openAddSheet : () => setSheet(true)} aria-label="Add photos, files or a repository" aria-haspopup="dialog">
                <Plus size={22} />
              </button>
            </>
          ) : (
            <button type="button" className={`tool-btn add-tool${chat?.repo ? ' on-repo' : ''}`} onClick={(e) => {
              const box = e.currentTarget.getBoundingClientRect();
              // Above the button, unless there's clearly more room below it (the message box mid-screen on a new chat).
              const left = Math.max(12, Math.min(box.left, window.innerWidth - 332));
              const above = box.top - 20, below = window.innerHeight - box.bottom - 20;
              setSheetAnchor(above < 560 && below > above ? { left, top: box.bottom + 8 } : { left, bottom: window.innerHeight - box.top + 8 });
              setSheet(true);
            }} aria-label="Add files or a repository" aria-haspopup="dialog" title="Add files or a repository">
              <Plus size={21} />
            </button>
          )}
          {modelPicker}
          {settings.webSearch && searchAvailable && !ownSearch && (
            <span className="composer-chip">
              <Globe size={14} /> Search
              <button type="button" className="icon-btn xs" aria-label="Turn off web search" onClick={() => updateSettings({ webSearch: false })}><X size={12} /></button>
            </span>
          )}
          {project && !chat?.messages.length && (
            <span className="composer-chip" title={`New chat in ${project.name}`}>
              <FolderKanban size={14} /> <span className="composer-chip-text">{project.name}</span>
              <button type="button" className="icon-btn xs" aria-label="Remove from project" onClick={() => useStore.getState().setComposerProject(null)}><X size={12} /></button>
            </span>
          )}
          <div className="spacer" />
          {CANVAS_COMPOSER ? <>{meter}{canvas!.expand}</> : meter}
          {settings.privacyShield && (
            <button
              type="button"
              className="tool-btn shield-on"
              onClick={() => setUi({ settingsOpen: true, settingsTab: 'privacy' })}
              aria-label="Privacy shield is on"
              title={settings.privacyMode === 'ask' ? 'Privacy shield: asks before sending personal details' : 'Privacy shield: masks personal details automatically'}
            >
              <ShieldCheck size={17} />
            </button>
          )}
          <div className="composer-voice-controls">
            {canListen && (
              <button type="button" className={`tool-btn dictation-btn${listening ? ' recording' : ''}`} onClick={toggleMic} aria-label={listening ? 'Stop dictation' : 'Dictate'} aria-pressed={listening} title="Dictate a message to review before sending">
                <Mic size={19} /><span>{listening ? 'Stop dictation' : 'Dictate'}</span>
              </button>
            )}
            {/* With nothing typed, the send button becomes a hands-free voice conversation (when the browser can listen and speak). */}
            {!streaming && !text.trim() && !pending.length && canListen && canSpeak && !listening ? (
              <button type="button" className="send-btn voice-start" onClick={() => { unlockSpeech(); setVoiceOpen(true); }} aria-label="Start voice conversation" title="Start a hands-free voice conversation">
                <AudioLines size={19} /><span>Voice conversation</span>
              </button>
            ) : (
              <button type="submit" className={`send-btn${streaming ? ' stop' : ''}`} disabled={!streaming && !canSend} aria-label={streaming ? 'Stop' : 'Send'} title={streaming ? 'Stop (Esc)' : 'Send'}>
                {streaming ? <Square size={14} fill="currentColor" /> : <ArrowUp size={19} />}
              </button>
            )}
          </div>
        </div>
      </form>
      {projectMenu && (
        <div className="composer-options">
          <div className="composer-project-menu" role="group" aria-label="Choose project" onKeyDown={e=>{if(e.key==='Escape'){e.preventDefault();e.stopPropagation();setProjectMenu(false);}}}>{[{id:'',name:'No project'},...(settings.projects||[])].map(p=><button type="button" key={p.id} onClick={()=>{useStore.getState().setComposerProject(p.id||null);setProjectMenu(false);}}>{p.name}</button>)}</div>
        </div>
      )}
      {sheet && (
        <AttachSheet
          onClose={() => setSheet(false)}
          onPhotos={()=>photoInput.current?.click()}
          onCamera={()=>cameraInput.current?.click()}
          onProject={()=>{setSheet(false);setProjectMenu(true);}}
          projectName={project?.name}
          temporary={isTemporaryChat(chat)}
          memoryEnabled={Boolean(settings.memory)&&!isTemporaryChat(chat)}
          onMemory={()=>updateSettings({memory:!settings.memory})}
          onConnectors={()=>setUi({settingsOpen:true,settingsTab:'connectors'})}

          onFiles={() => fileInput.current?.click()}
          onCanvas={() => navigateScreen ? navigateScreen(() => useStore.getState().openCanvas()) : useStore.getState().openCanvas()}
          onAnalysis={() => useStore.getState().setUi({ runner: { lang: 'python', code: ANALYSIS_TEMPLATES.overview.code, analysis: true } })}
          onRepo={() => setUi(chat?.repo ? { workspaceOpen: true } : { repoPicker: true })}
          repoName={chat?.repo ? `${chat.repo.owner}/${chat.repo.repo}` : undefined}
          onCompare={() => setCompareOpen(true)}
          onImage={() => { setImageMode(true); setDeepResearch(false); setTimeout(() => input.current?.focus(), 0); }}
          onPrompts={() => window.dispatchEvent(new CustomEvent('mr:library', { detail: 'prompts' }))}
          onTool={(t) => window.dispatchEvent(new CustomEvent('mr:library', { detail: `tools:${t}` }))}
          onResearch={chat?.repo ? undefined : () => { setDeepResearch(true); setImageMode(false); setTimeout(() => input.current?.focus(), 0); }}
          compareDisabled={!canSend || codeExecution || pending.some(p => p.file?.videoUri)}
          onSearch={() => updateSettings({ webSearch: !settings.webSearch })}
          searchEnabled={Boolean(settings.webSearch)}
          searchAvailable={searchAvailable}
          onPrivacy={() => setUi({ settingsOpen: true, settingsTab: 'privacy' })}
          privacyEnabled={Boolean(settings.privacyShield)}
          anchor={touch ? undefined : sheetAnchor}
        />
      )}
      {CANVAS_COMPOSER ? <>{canvas!.scrim}{voiceOpen && <Suspense fallback={null}><VoiceMode onClose={() => setVoiceOpen(false)} /></Suspense>}</> : voiceOpen && <Suspense fallback={null}><VoiceMode onClose={() => setVoiceOpen(false)} /></Suspense>}
      {compareOpen && <CompareModelsModal prompt={seed ? seed.prompt : text} onPromptChange={seed ? value => setSeed((s) => s && { ...s, prompt: value }) : value => { setText(value); saveDraft(value); }} files={seed ? seed.files : pending.flatMap((p) => p.file ? [p.file] : [])}
        initial={seed?.model} note={seed ? 'Fresh answers to this reply’s question, using the conversation up to it. The original reply stays as it is.' : undefined}
        unavailableReason={streaming ? 'Wait for the current reply to finish before comparing models.' : seed ? undefined : !ready ? 'Wait for attached files to finish loading.' : codeExecution ? 'Turn off data analysis in the composer before comparing models.' : pending.some(p => p.file?.videoUri) ? 'Remove the video attachment before comparing models.' : undefined}
        onClose={CANVAS_COMPOSER ? () => navigateBack!(() => setCompareOpen(false)) : () => setCompareOpen(false)} onCompare={compare} />}
      {check && <PrivacyCheck findings={check.findings} unchecked={check.unchecked} onMask={() => dispatch()} onAsIs={() => dispatch({ privacy: 'asIs' })} onEdit={() => setCheck(null)} />}
      <p className="disclaimer">AI can make mistakes. Check important info.</p>
    </div>
  );
}
