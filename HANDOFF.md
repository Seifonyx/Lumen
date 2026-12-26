# Lumen handoff

Updated 2026-12-26. Supersedes every earlier checkpoint in this file.

## What Lumen is

Lumen is the owner's private AI workspace.

- **Web app:** https://lumen-chat.web.app. Invite-only; Firebase project `the-model-router`. React + TypeScript + Vite in `src/`. Chat with free and bring-your-own-key models, documents, knowledge, GitHub coding. **Fixes only, unless the owner asks for a web change; new features go to the iPhone app.**
- **Native iPhone app:** SwiftUI, iOS 26+, in `ios/`. Bundle `io.github.seifonyx.lumen`. Unsigned IPA; the owner runs it inside **LiveContainer** (installed by AltStore). This is where active work happens.

Both share the same Google/Firebase account and Firestore data. The native app writes chats in the web's schema, keeping web-only fields.

## Now

- **Released: 0.14.1 "Steadier diagrams", iPhone only (PR #198, merge bbfe6a1e, `native-ios-v0.14.1`; feed and IPA match, sha256 04e1328234…, 11221028 bytes). No web change, no deploy.** The 0.14.0 screen tests found it: on a slow first start the drawing page needed about 8 s, the limit was 8 s, and one miss left that diagram as code until the app was restarted.
  - `WebPictures`: the page starts while a diagram is still being written (`prepareForDiagrams`), limits are 15-20 s, and only a second miss counts as impossible. The log's `picture` line has `late`.
  - VoiceOver skipped formulas set in a line of text: `readsFormulas(in:)` reads the line out as words.
  - The UI test looked parts up by identifier, but the message row's identifier covers its children; it now uses what VoiceOver reads.
  - Checks: 300 core tests; PR run 51944673205 passed core, simulator build, IPA and both UI shards, `testRepliesShowMathsDiagramsAndPages` included (first try). `testAReplyKeepsGoingAfterLeavingAndNotifiesWhenDone` failed once and passed on its automatic retry: the notification never came. Likely the test: its reply lasts 7.5 s and the slow simulator pressed Home about 7.4 s after sending.
  - **Waiting for the next release: `native/notify-0.14.2` (one commit, pushed, no PR).** The fixture's reply lasts 15 s in that test, and `ReplyNotifier` ends its background time only after iOS has taken the notification (before, it ended at once, so one could be lost). Syntax-checked only. Merge it into the next release's branch: an `ios/` merge to main without a new version makes publishing fail.
  - Unverified: everything on a real phone.
  - Next: the owner's report from the phone.
- **Released: 0.14.0 "Replies you can see", iPhone only (PR #197, merge 91df9cdf, `native-ios-v0.14.0`; feed and IPA match, sha256 d10b5bbfb8…, 11215414 bytes). Update 2 of the owner-approved plan (2026-12-26). No web change, no deploy.**
  - Maths: `MathText.swift` finds formulas; `MathViews.swift` draws them with SwiftMath 1.8.1 (MIT), set in the line or on their own. A post-build script keeps only the Latin Modern typeface. SwiftMath stops the app if its bundle is missing, so `MathDrawing` checks for it and falls back to plain characters.
  - Code: `CodeHighlighter.swift`; colours in `LumenPalette.code`, at least 4.5:1.
  - Previews: `WebDraft`/`DiagramSource` (core), `WebPictures.swift` (one out-of-sight web view at a time, no connection), `PreviewViews.swift` (cards and the full-screen page). Mermaid 13.0.0 (MIT) is in `ios/Lumen/Resources`. A diagram that can't be drawn stays code. A live page opened by the user can reach the internet; its picture in the chat can't.
  - Chat names: `ChatTitle.swift`, `ChatEngine.nameChat` after an answer; own and uncensored models name only their own chats; the web's `autoTitle: false` is respected. A typed name is never changed. An old chat is named the next time it is written in.
  - Checks: 300 core tests, app syntax check, packaging tests (the executable-bit one fails on Windows only), and twelve kinds of diagram drawn in WebKit with the app's own script. PR run 51931264924: core, simulator build, IPA and its verification passed; **compact/sync passed after release; in regular/features 13 of 14 passed and the new `testRepliesShowMathsDiagramsAndPages` failed twice** (see 0.14.1).
  - Unverified: everything on a real phone.
  - **Held back: `web/diagrams` (local branch, not pushed)** draws the same diagrams on the website. The owner hasn't asked for it, and the website takes fixes only. Type check, unit tests and a browser test pass in Chromium and WebKit. The isolation check fails until the owner approves changing `src/lib/ai/instructions.js`; that branch also adds a Mermaid entry to the audit's network list (its state diagrams have a method named `fetch()`; no network code). Until then a diagram made on the iPhone shows as code on the web.
  - Next: the owner decides on `web/diagrams` (asked 2026-12-26); then Update 3 after their go-ahead.
- **Released: 0.13.0 "Answers you can rely on" + web (PR #195, merge 48c37e18, `native-ios-v0.13.0`; feed and IPA match, sha256 a99204f09a…, 9271784 bytes; web deployed as canvas from 7cfb267a, Deploy run 51828468333, live entry index-CmxQG9Lb.js). Update 1 of the owner-approved plan (2026-12-25).**
  - Why: Google's pricing page says search grounding is "not available" on the free tier for its current chat models; the iPhone capped every request at 48 KB; daily limits weren't tracked; `gemini-helium` (free, 2026-12-18) was marked paid and weak; Cerebras has no lasting free plan.
  - Web search: `WebSearch.swift` / `src/lib/web-search.ts` call `api.tavily.com` with the owner's key (approved endpoint), only the search words. Used for any model and for deep research; Gemini's own search is the fallback, and a refusal of it (429) retries without search. The key: Keychain slot `tavily`; account field `tavilyKey`, written by the web only. A key added on the iPhone isn't uploaded, like the others.
  - Limits: `UsageLimit` reads 429 bodies (Google, Groq, OpenRouter) and `ModelHealth` keeps `limits` across launches. Auto and layouts skip such models; the tray shows "Back 10:00".
  - Reading: `AIModel.textBudget` per model (Gemini 600 KB, Groq 20 KB for its 8K tokens a minute); `ContextWindow.fit`/`trimmed`. `OfficeReader` (own unzip) reads docx/xlsx/pptx; scanned PDF pages go through Vision on the phone (English, Arabic). Files up to 30 MB, 400 KB of text each, 700 KB per message.
  - Long chats: `Recap` writes the web's `summary` on the chat document.
  - Checks: PR run 51826871018: core, simulator build, IPA and the compact/sync UI shard passed; regular/features passed on a rerun. Full web Tests passed on main.
  - Unverified: a real Tavily key; OCR, Office files and the new screens on the phone; whether Google really refuses search on the owner's key.
  - Next: Update 2 (above), then Update 3 (Gemini Live voice) after the owner's go-ahead.
- **Released: 0.12.1 "Waiting in line" + web (PR #192, version fix PR #193, merge 00a4050b, `native-ios-v0.12.1`; feed and IPA match, sha256 e6119d37a8…, 9076009 bytes; web deployed as canvas from 259797bf, Deploy run 51630026192, live entry index-BEDp8Kow.js).** The owner wants a strong uncensored model for free (no card, no credit; saved as a standing rule). AI Horde (`https://oai.aihorde.net/v1`, public guest key `0000000000`) is the one that fits: volunteers' GPUs, uncensored text allowed, 40-90 s or more in line, about 512 tokens per reply, and volunteers could read messages. Kaggle's use policy rules it out; Modal needs a card (dropped).
  - An SSE comment from an own endpoint means "still in line": `ReplyChunk.waiting(QueuePlace)` and the web's `waiting` event restart the time limits, up to 5 minutes (`ReplyTimings.queue`, `timeouts.queueMs`), and show the place. Other providers' comments change nothing. `ReplyChunk.cutOff` adds the length-limit notice the web already had.
  - Checks: 262 core tests, web type check and unit tests; the web app in the local preview against the live AI Horde. Unverified on the phone.
  - PR #192's run 51617149491 passed everything, both UI shards included; PR #193 (51630055553) passed core, builds and IPA. #192 lacked the version bump (a same-size edit within the same second as a checkout, which git didn't notice), so `test_release_version.py` now checks MARKETING_VERSION against the release notes title.
  - A merge reuses the PR's build only while that run is still going or fully passed. When GitHub has no free Mac, jobs are cancelled after 15 minutes: rerun the failed jobs before merging, not after.
  - Next: the owner's report from the phone with AI Horde.
- **Released: 0.12.0 "Your own models" + web (PR #190, merge 283e8345, `native-ios-v0.12.0`; feed and IPA match, sha256 b4070479d1…, 9063726 bytes; web deployed as canvas from 0a8a167e, Deploy run 50952373324, live entry index-tuJ8Rxw7.js). Owner approved the plan 2026-12-22: web changes for this feature, paid OpenRouter IDs chosen by hand, and keys going to servers they add.**
  - One account-document field, `customModels` (`endpoints` with keys and models, `models` added by ID or marked): `CustomModels.swift` on iPhone, `src/lib/ai/custom-models.js` on the web. A server's model is `custom:<endpoint>/<model>`; the endpoint ID never changes, so a new URL keeps layouts and chats. iPhone keys are in Keychain (`custom.<id>`), the rest in Application Support `CustomModels-<account>.json` with a `pending` flag. The web writes the field only when it changed it. No rules change.
  - Test connection: `/v1/models`, then Ollama `/api/show` or LM Studio `/api/v0/models` for abilities. New ones default to tools off, uncensored on. Plain http only on local addresses. The web calls servers directly (never the relay), so they need CORS.
  - Auto (`AIModel.allowedInAuto`, web `allowedInAuto` in `planRoute`) never uses uncensored models or paid ones added by ID. Names like dolphin/abliterated count as uncensored unless marked otherwise.
  - Offline: the chat request is checked against `/models` with 4 s patience; `ReplyFailure.offline` / web status `offline` skips that endpoint for 2 min (`ModelLayout.reachable`, `planLayout`), until edited.
  - Layouts are shared through `settings.layouts` (`SharedLayouts`; extra field `moveOnAfter`). The iPhone's own join once per account (`lumen.layoutsAccount`, `lumen.layoutsPending`).
  - No tools: Gemini still searches or watches for the model; without a Gemini key the reply gets a one-line notice (`notices`, shared).
  - Checks: PR runs 50945526540 (core, build, IPA, both UI shards) and 50945526536 (web), and full Tests 50952328400 on main passed. The web form, picker, chat and notice were seen in the local preview against a stand-in server.
  - Unverified: a real Ollama, LM Studio, vLLM or Kaggle server; anything on the phone, including Layouts syncing both ways. Next: the owner's report; pull diagnostics (`custom_saved`, `layouts_failed`, attempt kind `offline`) if something fails.
- **Released: 0.11.2 (PR #188, `native-ios-v0.11.2`; feed and IPA match, sha256 272d01ec3a…, 8908724 bytes; run 50505846821 core, build, IPA and both UI shards passed; table look unverified on device):** the owner's screenshot showed 0.11.1's Grid table drawing wrapped cells over the rows below (the Grid sized rows for one line). `MarkdownTable` now measures each column with UIFont (capped at ~62% of the reply, 150–260 pt; headers may wrap to two lines), lays rows out as HStacks with `fixedSize(vertical:)` so every cell matches the tallest, and gives spare width to text columns.
- **Released: 0.11.1 polish (PR #186, `native-ios-v0.11.1`, 2026-12-19; feed shows 0.11.1, IPA sha256 36b2d62220… size 8906741 matches), from the owner's recording and list.** Glass backdrop (`LumenGlassBackdrop` in LumenTabBar.swift; ChatView measures the composer to start it halfway down the box). Tray: mode tiles two across (`containerRelativeFrame(count: 2)`, view-aligned paging), disc icons, a "Providers" header, the provider in use stays closed with a checkmark line. `ModelTraitsLine` falls back to symbols (`ViewThatFits`). Replies: grouped muted cites, aligned list markers, list indents normalised to levels, new `MarkdownTable`. `SidebarSwipeExclusions` + `.keepsSidebarSwipe()` keep table/code swipes off the sidebar. Gemini: reasoning-only streams are `emptyResponse`; a chosen model retries once without tools (`retried`); `manualFirstWord` 90 → 40 s. `ModelLineup.chats` drops guard/speech/embedding models (the owner saw Auto pick Groq's prompt guard: a 400). Tests: `aChosenModelThatOnlyThinksIsAskedOnceMore`, `ModelLineupChatTests`. Run 50495572557: core, simulator build, release IPA and both UI shards passed. Unverified on device: the glass look, the tray tiles, Gemini retries in real use; ask the owner, and pull diagnostics if Gemini still hangs (look for `attempt` why=retry and `attempt_failed` kinds).
- **Released: 0.11.0 "Tools" (PR #184, merge 8c82a76c, `native-ios-v0.11.0`, 2026-12-19 13:09Z; feed shows 0.11.0, IPA sha256 469ca4ae51… size 8882311 matches).** Design canvas: https://claude.ai/artifact/MrV15N4psTkp9R2TpBiw2T. Owner rules: everything is built in (no buttons for search, links or video); the composer's + stays a + and holds the few real tools (Deep research); nothing goes in the model tray; drop unnecessary descriptions.
  - 7ff7bb11 models: provider SVGs normalised (Gemini's icon; unverified on device). `ModelLineup` drops snapshots, duplicate aliases, superseded and retired families. Free is per model (`AIModel.isFree`). A 404/410 model is hidden for 7 days. Each provider is its own card in the tray. Tests: `ModelLineupTests`.
  - d1cb98f3 web: `WebTools.swift`, `ChatEngine.prepareTools`. Fresh-facts messages give Gemini `google_search`; other models get a helper Gemini's notes and numbered sources (`LumenRuntime.webHelper`). Links read through r.jina.ai (new endpoint, as on the web). YouTube goes to Gemini as `fileData`. Cites, sources pill/sheet (`WebViews.swift`); `sources` syncs. Tests: `WebToolsTests`.
  - 0e8c92de deep research: + menu toggle (`deepResearch`), `Research.swift` plan → 3 Gemini searches → cited brief; `ResearchCard`; `research`/`deepResearch` sync.
  - f6943d77 made things: `ReplyAbilities.instructions` (date, language, the web's file and chart formats) leads every request when `webTools` is on. ```chart → `ChartBlockView` (Swift Charts). ```file:Name.ext → `FileCard` (Quick Look + share); `OfficeWriter` writes docx/xlsx/pptx on the phone (validated with python-docx/openpyxl/python-pptx), PDF via `PDFMaker`. Picture requests (`ImageIntent`) → `ImageMaker` (Cloudflare FLUX first, else Hugging Face; existing keys) → `MadeImage` with Save/Share (`NSPhotoLibraryAddUsageDescription`). Fences may be longer than 3. Tests: `MadeFilesTests`.
  - Latest commit: Talk (`TalkView`; Send's place while the box is empty, id `talk`; UI test `testTalkHoldsASpokenConversation` in the features shard; empty-box UI checks now look for `talk`). Project files (`Knowledge.swift`: `KnowledgeIndex` BM25, `KnowledgeStore` per account+project in Application Support/Knowledge; `ProjectFilesSection`; `KnowledgePill`; `knowledgeSources` syncs). Tests: `KnowledgeTests`.
  - Checks: run 50486674152 (d095bb70): simulator build, release IPA and both UI shards (compact/sync, regular/features incl. the Talk test) passed; core failed only on the UI-test count (22 → 23, features 12), fixed in bcf1898c. Run 50489813085 (bcf1898c): core Swift tests (all new suites) and release IPA verification passed; merged on those per the release-speed rule. Office samples open in python-docx/openpyxl/python-pptx.
  - Unverified on device: Gemini icon, real Google Search grounding and r.jina.ai reads, real FLUX calls, Talk's switch between listening and speaking, PDF layout. Ask the owner how these behave on the phone; pull diagnostics if a tool fails.
- **Released:** 0.8.0 (#175), 0.8.1 (#176), 0.9.0 (#177: tab pages, chats-only sidebar, provider icons) and **0.9.1 (#179, `native-ios-v0.9.1`, 2026-12-19; feed shows 0.9.1)**: flat tab bar under the composer (`LumenTabBar`, pages leave room via `\.lumenTabBarRoom`), sidebar foot account pill + round New chat, Library search in the nav drawer, Temporary chat only in an empty chat. 0.9.1's regular/features UI shard was cancelled by a push, so its model-sheet bottom bar never ran in UI tests (that sheet is now replaced anyway). Release order: main publishes once "Verify the release IPA" passes, UI shards report after (`reuse_pr_run.py`); `full-tests` label runs all four shards.
- **Released: 0.10.0 "Layouts" (PR #180, `native-ios-v0.10.0`, 2026-12-19 03:28Z; feed shows 0.10.0).** Design: canvas https://claude.ai/artifact/H42HcyrQas2kAVa7GWemya.
  - Composer (`ChatView.composerBar`, `ComposerAttachments(field:controls:)`): solid `ComposerSurface`, two rows: text field; + | model chip (`chooseModel`: "Model: Auto" / "Model: X layout" / "Model: name") | mic | Send. At accessibility sizes: 2 lines, buttons capped at 50 pt, chip shows the mark only. Colours `LumenPalette.composer*`, `control`, `controlStroke`.
  - Top bar shows the chat title (`chatTitle`). `ModelSwitcher`/`ModelSheet` are gone.
  - `ModelTray.swift`: medium/large sheet "Models"; filter menu top-left, + Connect top-right, search in the bottom bar (typing or opening the layout editor expands it). Cards: Auto (`model-auto`), layouts ("<name> layout", context menu Edit/Delete), New layout (`newLayout`). Your models (max 4, `model-your-…`), All models by provider (`model-<provider>-<id>`). `LayoutEditor` (`layoutName`, drag/delete list, `layoutAddModel` pushes "Add a model" with `layoutPick-<provider>-<id>`, wait picker, move-on-failure toggle, `saveLayout`).
  - LumenCore `ModelLayout.swift` + `ChatEngine.submit(... order: ReplyOrder?)`: layouts in `@AppStorage("lumen.layoutsJSON")` (device-local), selection `lumen.activeLayout`. The race keeps the layout's order (paid models too), adds the next model when the newest hasn't started after the wait, stops on failure if `moveOnFailure` is off; routes read "<layout>: the first choice was …".
  - Checks: core tests (incl. 4 layout race tests) and the release IPA passed on fb5cb033. Last PR run 50437022129: compact/sync passed (largest-text composer fix holds); regular/features failed the Auto test: the pushed "Add a model" page ignored every tap (and the retry lost a tap on "Thought process").
- **Released: 0.10.1 (PR #182, `native-ios-v0.10.1`, 2026-12-19 07:38Z; feed shows 0.10.1), from the owner's phone screenshot and second list.**
  - The tab bar's 14 pt fade lay over the composer's lower edge. `LumenTabBar(backdrop:)` is false on the chat tab; `ChatView` draws the canvas backdrop behind the composer (from halfway down it to the screen edge) instead.
  - Composer buttons sit 12 pt in from the box edge on all sides; `ComposerSurface` radius 30 (18 + 12).
  - The layout editor's "Add a fallback" opens an inline searchable section (`layoutSearch`, `layoutPick-…`, `layoutCancelAdd`) instead of a pushed page; `LayoutModelPicker` is gone.
  - Owner's second list: the model chip shows `ModelNames.short` (LumenCore, drops owner prefixes, Instruct/IT/Preview, dates, brackets; `ModelNamesTests`), scales to 0.8 and now has `layoutPriority(1)` (at -1 the Spacer took the room, which caused the "…"). "Your models" and the recents store are gone from the tray; Favourites is always in the filter menu with a "No favourites yet" empty state. Tray Connect is a `server.rack` "Providers" button (id unchanged `modelsConnectProvider`); "Router" is renamed "Providers" everywhere in the UI (Firestore `modelRouter` and `WorkspaceRoute.router` names kept).
  - UI tests: the composer must sit ≥ 6 pt above `tab-chat` (both themes); Favourites filter empty state in the Auto test; one retry on the reasoning toggle; nav bars renamed "Providers".
  - Checks on 393b96c3 (run 50459938218): core tests (incl. `ModelNamesTests`), release IPA, and both PR UI shards (compact/sync, regular/features) passed. The `chat-dark` screenshot shows the full composer outline above the tabs. The owner's answer was 0.11 (above).
- **Later:** pull phone diagnostics after the owner updates (a "Stopped" empty Gemma reply); the Cloudflare key error is the owner's settings.

## 0.6.3, updates inside Lumen (released 2026-12-18)

- Merged in #165 (`c27d1548`). Published as prerelease `native-ios-v0.6.3`, build 138. The feed carries `sha256` `04d2200c…0fd7a` and size 7625046; the downloaded IPA matched both.
- **Behaviour:**
  - Lumen reads its own feed (`raw.githubusercontent.com`, approved by the owner) at most every 6 h, and offers a newer version once.
  - **In LiveContainer**, it downloads the update, checks it, and swaps its own app folder. It keeps `LCAppInfo.plist` but drops `LCPatchRevision`, so LiveContainer re-signs Lumen on the next open from its list. Then it opens that list.
  - **Under AltStore or SideStore**, it hands the IPA to that store's `install?url=` link, telling the stores apart by the `altstore-…` or `sidestore-…` scheme each adds when signing.
  - Code is in `LumenCore/AppUpdate.swift`, `Lumen/Services/AppUpdater.swift` and `Lumen/Views/UpdateSheet.swift`.
- **Checked against source:** LiveContainer 3.8.0 and AltStore Classic 2.3.
- **Unverified on the phone:** the real hand-off and re-sign. The first possible in-place update is 0.6.3 to the next version.
- **The owner's phone (read over USB on 2026-12-18):**
  - iPhone 13 Pro, iOS 27.2.1.
  - AltStore 2.3.4; no SideStore.
  - LiveContainer 3.8.0, installed by AltStore (team `7938U8PBVR`, bundle `com.kdt.livecontainer.7938U8PBVR`).
  - **Lumen 0.6.3 is installed in LiveContainer** (checked over USB 2026-12-18): `Documents/Applications/io.github.seifonyx.lumen.app`, `LCPatchRevision` 7, its own data container, and it has launched (Preferences and Application Support/Lumen exist). It keeps its own bundle ID.
  - **Inside LiveContainer, app extensions and system entry points don't reach Lumen:** widgets, Control Center and Action-button controls, Siri/Shortcuts and a share extension all belong to the host app. So Phase 3's share extension is dropped.
  - A standalone AltStore install would get suffix `7938U8PBVR`, which has no Firebase client, so Lumen would crash at launch. Inside LiveContainer, Lumen keeps its own ID.
- **Reaching the phone:** `D:/Development/Tools/pmd` (pymobiledevice3) over USB.
  - Its CLI JSON is garbled on Windows, so use the Python API with asyncio (`InstallationProxyService`, `HouseArrestService` for `com.kdt.livecontainer.7938U8PBVR`).
  - `pymobiledevice3 developer dvt screenshot` works.

## Current state

- **Latest native release: 0.6.3** (updates inside Lumen; see above). Before it, 0.6.2 shipped in #163.
  - **0.6.1 (#162):**
    - Voice dictation (on-device speech) and Read aloud.
    - Siri and Shortcuts: Ask Lumen, New Lumen chat, Talk to Lumen.
    - `lumen://new?prompt=` links fill the composer and never send.
    - Replies keep going after you leave the app, then post a local notification (can be turned off in Settings).
    - The keyboard hides on send, and the sent question pins to the top while the reply writes below.
    - It also includes 0.6.0, which was never published on its own.
  - **0.6.2 (#163):**
    - Home Screen widget "Ask Lumen" (small and medium), Lumen Lock Screen widgets.
    - Control Center, Lock Screen and Action-button controls: "New Lumen Chat" and "Talk to Lumen".
- **Earlier:**
  - Phase 0 and 1: shell, account, streaming, sidebar, Markdown, glass composer.
  - Phase 2, 0.5.0–0.5.3: Projects, Auto routing, Library, Memory, Export.
- **Nothing from 0.4 onward has been confirmed on the owner's physical iPhone.** Every check so far ran in CI simulators.
- **Web production** was last deployed 2026-11-07 (`223b47c`). Since then, main has small web changes in `src/lib/sync.ts`, `src/lib/delete-account.ts` and a few CSS files that have **not** been deployed. Run `npm run handoff` to see the live state.
- **No open PRs.**

## The phased plan (owner's)

Plan artifact: https://claude.ai/artifact/GRPpkuK6yMvdAaeFsCpom9

| Phase | What | Status |
|---|---|---|
| 0 | one app, honest state | done |
| 1 | iOS 26 shell | done (0.4.x) |
| 2 | daily-driver parity | done (0.5.x) |
| 3 | iPhone-only features | voice, Siri, notifications and widgets done (0.6.x). **Share extension not started.** Handoff to the web was deferred because the web can't open a chat from a link. |
| 4 | proposed: iPhone feedback round, then speed, offline and sync reliability; hands-free voice conversation; faster releases | folded into Phase 5 |
| 5 | **the big update, 0.7.x:** what the web has and the iPhone lacks (below) | planned 2026-12-18; waiting on the owner's go-ahead |

### Phase 5, the big update (0.7.x)

The iPhone app is a good chat shell, but it reaches 4 providers (Groq, Gemini, OpenAI, Anthropic) with no tools. The web reaches about 14 providers and has web search, research, images, documents, knowledge and coding. Each release below ships on its own, with tests in CI, and gets checked on the owner's phone over USB.

1. **0.7.0, all your models.**
   - Every provider the web supports, with the keys already in the Lumen account: OpenRouter, Cerebras, Mistral, DeepSeek, Cohere, Perplexity, GitHub Models, NVIDIA, Hugging Face, and Cloudflare through the owner's provider relay.
   - A model picker with search, favourites, and what each model can do: images, PDFs, reasoning, web.
   - Reasoning shown while thinking models think.
   - **Needs the owner's OK:** it adds network endpoints, namely those providers' official APIs and the existing relay Worker. The web's adapters are in `src/lib/ai/providers.js`.
2. **0.7.1, the web:** web search with numbered sources, using Gemini grounding like the web; read a link; summarize a YouTube video. The web's versions are in `src/lib/free-tools.ts`.
3. **0.7.2, hands-free voice conversation:** talk, hear the reply, and Lumen listens again. It builds on 0.6.1's dictation and Read aloud.
4. **0.7.3, make things:**
   - Image generation, as on the web (`src/lib/images.ts`).
   - Charts inside replies.
   - Word, PowerPoint and Excel files to open and share (`src/lib/generate`).
5. **0.7.4, deep research:** several searches become one report with sources (`src/lib/research.ts`).
6. **0.7.5, knowledge:** project files that Lumen searches when answering (`src/lib/knowledge`).
7. **Later, each its own decision:** GitHub coding, comparing models side by side, the privacy shield, prompts and assistants. Speed, offline and sync reliability go into whichever release touches that code.

## Next steps, in priority order

1. **Ship 0.7.1, then read the phone's diagnostics** to find the stutters and the bugs the owner saw, and fix them.
2. **The phone round runs alongside:** the owner uses 0.6.3 in LiveContainer, and anything broken ships as a fix release before or with 0.7.0. Untested on the phone so far: mic dictation and Read aloud, and tapping a reply notification (if Lumen opens blank, look at `ReplyNotifier.userNotificationCenter(_:didReceive:)` → `LumenRequests.openChat` → `RootView.openNotifiedChat()`). The first update inside LiveContainer (0.6.3 → 0.7.0) also tests the self-updater for real.
3. **The rest of Phase 5, in order** (above).
4. **Optional web deploy** of the undeployed `src/` fixes (Deploy workflow, `presentation=canvas`).
5. **Housekeeping:**
   - Update the public live context: `docs/lumen-context/CURRENT_STATUS.md` on branch `docs/lumen-live-context`. It still describes 0.5.x.
   - Retire old Capacitor references there.

## Where everything lives

- **Repo:** `github.com/Seifonyx/Lumen`.
  - Work only on branches from `origin/main`.
  - Native branches are named `native/<topic>`; docs branches `docs/<topic>`.
- **Native app (`ios/`):**
  - `project.yml`: XcodeGen; `MARKETING_VERSION` is bumped per release.
  - `Lumen/`: the app, with `Views/`, `Services/` and `App/`.
  - `LumenCore/`: a Swift package of pure logic with swift-testing tests; it runs on Linux.
  - `Shared/`: App Intents used by the app and the widget.
  - `LumenWidgets/`: the WidgetKit extension.
  - `LumenUITests/`: the XCTest UI suites.
  - `release-notes.json`: the notes for each release.
  - `scripts/`:
    - build and test runners;
    - `package_ipa.py` (IPA validation);
    - `publish.py` (GitHub release plus feed update);
    - `reuse_pr_run.py` (reuses a PR's verified build on main);
    - `native_test_server.py` (the local provider fixture).
  - `tests/`: Python tests for those scripts.
- **SideStore feeds:** `ios/sidestore-source.json` and root `sidestore-source.json`, both updated by each release. `publish.py` copies the IPA's `NS*UsageDescription` keys into `appPermissions.privacy`; SideStore rejects a mismatch.
- **CI:** `.github/workflows/ios-native.yml`.
  - **Jobs:**
    - core: Linux Docker `swift:6.2`, Python tests.
    - One simulator build.
    - Four UI shards: compact or regular iPhone × `sync` or `features` suites (11 and 11 tests).
    - Release IPA archive, verify, then publish on main.
  - On main, the `reuse` job takes the verified artifact from the merged PR's run when `ios/` and the workflow are unchanged, so publishing takes about a minute.
  - A PR run takes 30–40 minutes. macOS runners are sometimes unavailable; such a run is *cancelled*, not failed. Re-run it.
- **Web:**
  - `src/`, `tests/`.
  - `scripts/handoff.mjs` (`npm run handoff`).
  - Deploy workflow `.github/workflows/deploy.yml` (`presentation=canvas`).
  - Provider relay Worker `server/provider-relay`.
  - Firestore rules in `firestore.rules`.
  - See AGENTS.md.
- **Firebase:**
  - Project `the-model-router`.
  - The native public client config is in `ios/Lumen/Resources/FirebaseClients.json` (public; not a service account).
  - Clients exist for the base bundle and for SideStore's `M2WDSAZ2A5` suffix.
- **Public live context:** branch `docs/lumen-live-context`, folder `docs/lumen-context/`. Public-safe only.
- **Archived/legacy branches (do not merge):**
  - `experiment/ios-sideload`: the old Capacitor iPhone app (1.1.0), superseded by `ios/`.
  - `archive/codex-capacitor-leftovers`: untracked Codex files saved from a local checkout.
  - `codex/*`: old Codex work; #150 is closed and replaced by #152.
- Merged branches remain on origin and can be deleted.

## Decisions and why

- **Native first.** The owner wants an iPhone app that feels like the AI apps they use. The web gets fixes only.
- **SideStore, unsigned IPA, $0.** There is no paid Apple developer account; spending must stay at $0.
- **Standing authority:**
  - Owner, 2026-11-11: "Publish any update from now on without waiting for me", and "If there's anything you would like to do you have my approval".
  - Under it: merge green PRs, publish native releases, then tell the owner the next step.
  - Escalate auth changes, Firestore rule changes, new network endpoints and anything costing money.
- **Every native feature ships with** design polish, accessibility (VoiceOver labels, Dynamic Type), Light and Dark, and functional XCTest coverage.
- **Reports to the owner** end with a plain-language summary of what changed for them, by area.
- **Behaviour modelled on ChatGPT and Claude:**
  - The sent question pins to the top while the reply writes below it.
  - The keyboard hides on send.
  - Replies continue in the background and notify.
- **Links never auto-send.** `lumen://…&send=1` is honoured only in DEBUG simulator UI tests; App Intents send only when the user invoked them.
- **Notifications are local only**; there is no push server. Temporary chats hide the reply text.
- **Handoff to the web is deferred**, because the web can't open a chat from a link.

## Gotchas and rules

- **LumenCore tests on this PC (WSL Ubuntu):**
  - Swift 6.2 is at `~/toolchains`. On Ubuntu 26.04 it needs `libxml2.so.2` and ICU 74, extracted from the noble debs into `~/toolchains/compat`.
  - `~/sw.sh` sets up the environment. Link with lld (`-Xswiftc -use-ld=lld`); `ld.bfd` fails on `swift::threading::fatal`.
  - Build: `wsl -e bash -lc '~/sw.sh swift build --build-tests --scratch-path ~/lumen-build -Xswiftc -use-ld=lld'`
  - Run: `wsl -e bash -lc '~/sw.sh swift test --skip-build --scratch-path ~/lumen-build'`
- **Secrets and data:**
  - Never commit, log or send secrets or user data.
  - QA is synthetic only: Firebase emulators and a local provider fixture. No real accounts, keys or paid inference.
  - Never print credentials.
- **Git:**
  - Never force-push and never work on `main` directly.
  - Don't enable auto-merge. Merge with `gh pr merge --merge --match-head-commit <sha>` after green CI on that exact head.
  - Commit trailer: `Co-Authored-By: Claude Opus 5.5 <noreply@anthropic.com>`. PR bodies end with the Claude Code line.
- **Windows Python edits:** open files with `encoding='utf-8', newline=''`. cp1252 and CRLF once broke builds and caused whole-file merge conflicts.
- **SwiftUI:** a long `ChatView.body` hits a type-check timeout, so keep the view split into helpers. `SensoryFeedback.Weight.soft` doesn't exist.
- **GitHub Actions:** dependents of a skipped job are skipped too, unless their `if:` includes `!cancelled()` explicitly. The workflow relies on this.
- **Releases:** a release must bump `MARKETING_VERSION`. Merging a PR without a new version would republish the same tag from a different commit.
- **Flaky simulator behaviour** to read around when a UI test fails:
  - It sometimes stalls on an animation for 60 s (tests carry an `executionTimeAllowance`).
  - It can ignore taps on notifications.
  - It can split fast typing (`enterDraft` waits for the full text).
  - Check the failure screenshots in the run artifacts before changing app code.
- **Pinning:** the room under a pinned question is sized from the tallest height the screen has had (`pinRoom`), because sending happens while the keyboard is still open. The pin holds until the user scrolls or taps Latest.
- **Local Windows test:** `test_packages_device_app_and_records_actual_metadata` fails on Windows even on main. Ignore it locally; it passes in CI.

## Open bugs and unverified

- **Notification tap-to-open:** unverified; see Next step 1.
- **Hardware not checked on a real iPhone:**
  - Real mic and TTS voice.
  - Siri phrases.
  - Background time limits.
  - Widgets and controls.
- **Compact simulator:** touch-and-hold on a sidebar chat sometimes registered as a tap. The test retries; confirm on the device.
- **Library** shows files only from chats cached on the phone. A web chat's files appear after that chat is opened once.
