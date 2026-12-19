# Lumen handoff

Updated 2026-12-18. Supersedes every earlier checkpoint in this file.

## What Lumen is

Lumen is the owner's private AI workspace.

- **Web app:** https://lumen-chat.web.app. Invite-only; Firebase project `the-model-router`. React + TypeScript + Vite in `src/`. Chat with free and bring-your-own-key models, documents, knowledge, GitHub coding. **Fixes only; new features go to the iPhone app.**
- **Native iPhone app:** SwiftUI, iOS 26+, in `ios/`. Bundle `io.github.seifonyx.lumen`. Unsigned IPA; the owner runs it inside **LiveContainer** (installed by AltStore). This is where active work happens.

Both share the same Google/Firebase account and Firestore data. The native app writes chats in the web's schema, keeping web-only fields.

## Now

- **Released 2026-12-18:** 0.8.0 "Sections" (PR #175) and 0.8.1 (PR #176: 44-point top buttons; Recent/Favourites model rows got their own identifiers, `model-recent-…`/`model-favourite-…`, after 0.8.0's post-release UI run found duplicate matches). Both live in the SideStore feed. Release order: main publishes once "Verify the release IPA" passes, UI shards report after (`reuse_pr_run.py`); `full-tests` label runs all four shards.
- **In progress: 0.9.1, branch `native/flat-tabs-0.9.1`.** Owner's phone showed the tab bar covering the composer (an outer `.safeAreaInset` never reached inside the NavigationStacks) and said it looked like a plain glass bar, not Claude's. Rebuilt from the recording frames: flat row of icons on the page (no glass), soft pill under the open tab that follows a sliding finger with a name tag; bar is an overlay and pages leave room via `\.lumenTabBarRoom` (ChatView composer padding, `TabBarRoom` on Projects/Library roots). Also in 0.9.1 (owner's list): sidebar foot = account pill (photo via AsyncImage over initials, name; `openSettings`) + round accent New chat (`sidebarNewChat`), search alone at top; Models: Recent section removed, search in the bottom bar with a + (`modelsConnectProvider`) beside it; toolbar shows Temporary chat only in an empty chat (or while temporary) and New chat only once a chat has messages. Parse-checked only; PR #179; next: check CI screenshots, merge, publish.
- **Released: 0.9.0 (PR #177, tag `native-ios-v0.9.0`, 2026-12-19; feed shows 0.9.0).** Published after the release check with `full-tests` removed at the owner's request: run 3's UI shards passed except compact/sync (cancelled by a push); its latest test fixes (`--lumen-no-drag`, project back step) are unverified on CI. **Next:** watch the post-merge UI shards; fix anything in 0.9.1; pull phone diagnostics after the owner updates. It was built from the owner's plan after the mockups (canvas https://claude.ai/artifact/3t74WenFpfo3ehipKRNgkh) and a screen recording of Claude's tab bar:
  - Tabs (`LumenTabBar.swift`, `RootView`): Chat, Projects and Library are full pages with a glass tab bar at the foot (open tab's pill shows its name; swipe along the bar; touch and hold for recent chats/projects), like Claude's Nov 2026 redesign, not inside the sidebar (owner corrected the first build). The chat stack stays alive behind other tabs (opacity + accessibilityHidden); Projects (`ProjectsPage`, its own `projectPath`) and Library are built when shown. The bar hides for the keyboard and pushed pages; any chat opened from anywhere switches to the Chat tab (`perform`).
  - Sidebar (`SidebarView.swift`): chats only. Header "Chats" with search and account (Settings) circles; New chat capsule at the foot (accent).
  - Sections: plain headings like Recents (name + chevron), no tiles or chips; "+" by Recents makes one; moving is still touch-and-hold › Move to section, or drag.
  - Model picker: title tap opens `ModelSwitcher` (popover: Auto, 3 recent, All models › full sheet). The sheet's filter chips became one menu (`modelFilter`, single choice); no "best of yours" cards; long-press › Details opens `ModelDetailsSheet`.
  - Provider icons: `ios/scripts/provider_icons.py` writes the web's vendored marks into `Assets.xcassets/ProviderIcons` (template SVG); `ProviderMark` draws them mono on a neutral tile. Licence shown in Settings › About › Acknowledgements.
  - Colour: global tint is ink, switches use system green (`LumenSwitchStyle`), selection grey is neutral; Lumen's accent stays on Send, the sidebar action, primary buttons and message links.
  - Not verified: only `swiftc -parse` ran locally (all changed files parse); the app compiles only on CI. UI tests updated for tabs (`tab-chat|projects|library`, `projectsNewProject`), the switcher (`openModelPicker` taps `modelSwitcherAll`), and sidebar-open checks now use `openSettings`.
  - **Idle fix (found by the full run):** `FrameWatch`'s CADisplayLink ran every frame forever, so XCTest waited ~60 s for idle after many steps (the 0.8.1 and 0.9 timeouts) and the phone stayed at full refresh rate. It now runs only ~4 s after a screen change, scroll or sidebar slide, and while a reply streams. Toolbar glass now sits on the buttons (no separately sized glass shapes). Tab text scales with Dynamic Type (icons only at accessibility sizes; audit flagged the cap). Re-tapping the open tab pops to its first page.
  - **Run 2 (20833eda):** regular/features passed with no idle stalls. compact/sync still stalled ~60 s after each touch-and-hold on a chat row (draggable + context menu): UI tests now launch with `--lumen-no-drag` (rows stay draggable in the app). The project test goes back from the reopened project (its page has no tab bar). Run 3 (fa01ce43): compact/features, regular/sync and regular/features UI all passed (no stalls); only the post-run server check failed (Auto may answer with either fixture model, now accepted, fd7f48a4). Full run pending.
  - **Next:** push, PR with `full-tests`, fix compile errors CI finds, merge on "Verify the release IPA", check feed. Then: UI tests start signed in (launch argument).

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
