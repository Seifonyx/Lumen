# Lumen handoff

Updated 2026-12-18. Supersedes every earlier checkpoint in this file.

## What Lumen is

Lumen is the owner's private AI workspace.

- **Web app:** https://lumen-chat.web.app. Invite-only; Firebase project `the-model-router`. React + TypeScript + Vite in `src/`. Chat with free and bring-your-own-key models, documents, knowledge, GitHub coding. **Fixes only; new features go to the iPhone app.**
- **Native iPhone app:** SwiftUI, iOS 26+, in `ios/`. Bundle `io.github.seifonyx.lumen`. Unsigned IPA; the owner runs it inside **LiveContainer** (installed by AltStore). This is where active work happens.

Both share the same Google/Firebase account and Firestore data. The native app writes chats in the web's schema, keeping web-only fields.

## Now

- **In progress: 0.8.0 "Sections", PR #175 (branch `native/look-0.8.0`, stacked on 0.7.2, PR #174).** This is the owner's redesign list from 2026-12-18.
  - **Done:**
    - Sections (`Sections.swift`, `SectionViews.swift`, the sidebar).
    - The model picker, rebuilt in `WorkspaceView.swift`.
    - The inline `VersionSwitcher`; the versions sheet is gone.
    - Sidebar motion, in `RootView.setSidebar` and the drag.
    - Compact `LumenBarButton` toolbar buttons, using `.sharedBackgroundVisibility(.hidden)`.
  - **Sync:** the sections list is `nativeSections` on `modelRouter/{uid}` (mergeFields only). A chat's section is `nativeSection` on its chat document, sent through the metadata outbox. Firestore rules are unchanged.
  - **Sidebar dock:** account, "Search N chats" and New chat sit in one glass strip at the foot of the sidebar; the list scrolls under it. The owner's reference was Claude's sidebar, and they asked that it not be copied. It replaces the top search icon, the New chat row and the Settings row, and keeps their UI-test identifiers.
  - **Not verified yet:**
    - The app has not been compiled; only CI can build it. Watch it for iOS 26 API errors.
    - On the phone: sidebar feel, and the stutter log after 0.7.2.
  - **0.7.2's first CI run** failed one UI test on the compact iPhone, and it was the test's fault: the sidebar is now lazy, so a chat row below the fold isn't in the accessibility tree. UI tests now find chats with `sidebarRow(_:)`, which scrolls until the row exists.
  - **0.7.2's second run** failed `testConnectedDeleteCleansTheCloudConversation` on the regular iPhone, again the test's fault: after a delete the sidebar slides shut, and a tap on `openSidebar` mid-slide hit the model title and opened the model list. `openSidebar()` now waits for `sidebarNewChat` to go and the button to stop moving. The regular sync shard that run was a GitHub capacity cancellation (job never acquired a runner), not a failure.
  - **0.7.2 is folded into 0.8.0** (PR #174 cancelled, commented; GitHub marks it merged when #175 lands).
  - **0.8.0 CI (c677bf9b)** failed every UI test at one step: the sidebar dock's avatar ignored taps, so Settings never opened. The avatar's accessible frame had shrunk to its letter; the dock was a `GlassEffectContainer` with interactive glass inside each label. Fixed in 8d7e0da2: plain HStack, full-size content shapes, glass on the buttons. Not yet verified by a UI run. Because every test signs in through Settings, sections, the version switcher and the model picker have not been exercised by UI tests yet.
  - **Release order changed (owner, 2026-12-18), merged into this branch from `ci/publish-after-build`:** a new job "Verify the release IPA" (needs core + archive) produces the verified artifact; main publishes once it passes, reusing a PR run that is still running its UI shards (`reuse_pr_run.py`; a run with any failed job is never reused). Routine PRs run each UI group once on one iPhone size (compact/sync, regular/features: two Macs, one wave); a PR labelled `full-tests` at open/push, main and manual runs do all four. Owner declined paid CI; free runners only.
  - **Next:** when "Verify the release IPA" passes on this branch, merge #175 (`--match-head-commit`) and check the release and SideStore feed. Then watch the PR run's UI shards and fix anything they find in 0.8.1. Then make UI tests start signed in (a launch argument) to cut ~20 s per test.
- **In progress: 0.7.2, branch `native/smoother-0.7.2`, with fixes from the first real diagnostics** (pulled over USB 2026-12-18 from 0.7.1: 70 events, one session).
  - **What the log showed:**
    - No freezes over 250 ms.
    - 16 stutter windows lost 3.2 s of frames, with late frames of 50–180 ms on the chat screen and the sidebar.
    - Auto's plan took 104 ms on the main thread (`planMs`). It runs when the composer gets focus and again on send, both during the keyboard animation.
    - The hedge worked on real services: Gemini hadn't started after 2.5 s, so Groq was raced and answered in 0.35 s.
  - **Fixes:**
    - `ModelProfileCache` keeps each model's traits instead of running about 30 regexes per model per plan.
    - `AutoRouter.analyze` builds one compiled pattern per word list, instead of about 80 regex compilations per message.
    - `MarkdownBlocks.parse` and `MessageContent.inline` cache by text, because every message re-parsed on every streamed word.
    - The sidebar's chat list is a `LazyVStack` and is computed once per body.
  - **Checks:** LumenCore has 208 tests, including `SpeedTests`: four plans over 300 models in under 80 ms, in a debug build.
  - **Next:** release, then the owner uses it and the log is pulled again. If stutters remain, add main-thread stack sampling to `HangWatch` for late frames over 50 ms; that needs dSYMs from the archive to symbolicate.
- **0.7.1 "Smoother" is released** (#172, merged 2026-12-18). It is prerelease `native-ios-v0.7.1`; the feed's `sha256` `4635d274…` matches the IPA. The phone was still on 0.7.0 at release time. The owner updated to 0.7.0 in LiveContainer; over USB it read 0.7.0 with the same `LCDataUUID`. They report stutters and "some bugs", not yet described.
  - **Diagnostics:**
    - `LumenCore/Diagnostics.swift` writes an on-device JSONL log to `Application Support/Lumen/Logs`, kept 7 days and capped at 8 MB. Secrets, e-mail addresses and URL queries are redacted (tested).
    - `Lumen/Services/AppDiagnostics.swift` adds: launch info; crash-signal and unclean-exit markers; a main-thread hang watch (250 ms and over); a frame-stutter watch; MetricKit reports; and screen breadcrumbs via `.diagnosticsScreen`.
    - Both watches are off in UI-test runs, so XCTest can still see the app go idle.
    - Logged events: every reply step, Auto's plan, network timings per request, provider refreshes, sync (errors shown, listener, uploads, account keys, history loads), and slow saves.
    - Settings › Diagnostics has "Share diagnostics".
  - **Reading it:** with the phone on USB, run `D:/Development/Tools/pmd/Scripts/python.exe ios/scripts/pull_phone_logs.py --out <scratch folder>`. It copies the logs and prints freezes, stutters, first-word times by model, failed attempts and errors. Keep pulled copies out of git.
  - **Stutter fixes:**
    - ChatView rebuilt its usable-model list with an O(n²) check on every redraw; it now uses `ProviderConnections.usableModels` plus an index.
    - The whole chat history was saved on the main thread every 0.5 s while a reply streamed. Now it saves every 2 s on a serial background queue, and the final save waits for it.
    - The cloud's first sync saved the whole history once per chat; it is now batched with `ChatEngine.batchingSaves`.
    - Provider refreshes no longer rewrite Keychain or the model cache on the main thread.
    - Launch makes one Keychain look-up instead of 32.
  - **Checks:** LumenCore has 206 tests and Python 39. All four simulator shards passed on the merged head; one shard needed a rerun because no Mac runner picked it up.
  - **Next:** the owner updates inside Lumen and uses it until the stutter or bugs happen, then plugs in. Pull the logs with `pull_phone_logs.py` and fix what they show. Ask the owner which bugs they meant.
- **0.7.0 "all your models" is released** (#170, merged 2026-12-18). It is published as prerelease `native-ios-v0.7.0`. The feed's `sha256` `ae8d85b8…` and size 7866193 match the downloaded IPA.
  - **Waiting on the owner:** update to it from inside Lumen in LiveContainer, the first real self-update. Then check over USB that `Documents/Applications/io.github.seifonyx.lumen.app/Info.plist` reads 0.7.0 and `LCDataUUID` is still `33391A9C-…`, with chats kept.
  - **Providers:** 32, the web's `provider-config.js` list, in `LumenCore/Providers.swift`. They use three wire formats: OpenAI-compatible, Gemini and Anthropic.
    - Cloudflare goes direct with an account ID (`cloudflare.account` Keychain slot). iOS has no CORS, so no relay is needed.
    - Alibaba accepts only its official endpoints.
    - OpenRouter lists free models only.
    - Account keys import for every provider. The web's `providerAccess` switch is respected, except for OpenAI and Anthropic, which were imported before that switch existed.
    - The web's GitHub Models provider isn't ported, because it isn't in `provider-config.js`.
  - **Auto** (`AutoRouter`, `ModelProfile`, `ModelHealth`, `ChatEngine.race`):
    - **Best model for the task:** the web's scoring, ported.
    - **Latency:** a first-token EWMA learned on the device, a free backup raced against a slow start (free providers only, so no cost), one shared URLSession, and connections warmed when the composer gets focus.
    - **Fallback:** any failure before the answer, including errors inside the stream, moves on at once. Before, only errors raised when the stream opened did, so fallback never ran. A refused key skips that whole provider. Adaptive first-word deadlines apply, plus a stall timeout, a 60 s no-answer budget and at most 6 attempts.
  - **Screens:**
    - The model picker has search, favourites (swipe or context menu) and traits.
    - Providers are grouped into Connected, Free to start and Paid per use, each with a "Get a key" link.
    - Reasoning shows as "Thinking…", then a collapsible "Thought process". It is synced as `thinking`.
  - **Checks:** LumenCore has 195 tests, including `ReplyRaceTests`. All four simulator shards passed on the merged head.
  - **Not verified:**
    - Warm-up is skipped in the fixture build, so it is untested. Real providers' streams, Auto's timings and the hedge are covered only by fakes until the phone.
    - One CI run's connect test stalled for 32 s while typing and sent a cut-off message. It passed on the rerun and looks like the known simulator stall; if it recurs, investigate.
- **The source is now called "Lumen"** (#168), not "Lumen Native". The source identifier `io.github.seifonyx.lumen.native.source` is unchanged, so anyone who already added the source keeps it. `publish.py` keeps the source's own name.
- **Faster native CI (#166, merged 2026-12-18):** shards run the build's `.xctestrun`, so they skip `brew install xcodegen` and Swift package resolution. That saves about 3.5–5 min per shard; the slowest shard went from 30.2 to 25.2 min.
  - Test times are noisy, and one test can differ 2x between runs. Compare shard groups on the same iPhone size. The original sync/features split is balanced within noise.
  - **Waiting for a Mac is still the biggest variable:** 20–26 min on three of today's runs. The account has 5 concurrent macOS jobs, and Vesper's keeper holds one around the clock.
  - A one-Mac keeper for Lumen was measured and rejected: about 110 min, against about 30.
  - Remaining per-shard overhead:
    - about 1.5 min of the first `xcodebuild -version` waiting on the simulator boot
    - about 70 s for `npx firebase-tools` and the emulators
    - about 50 s for seeding and `simctl list`, then about 60 s for `simctl install`
- **Known:** a merge that touches `ios/**` without a version bump (CI-only changes) makes main's `Publish native SideStore build` fail. `publish.py` refuses with "already published from another commit; bump MARKETING_VERSION", nothing is republished, and the run shows red. That happened for #166.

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
