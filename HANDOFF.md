# Lumen handoff

Updated 2026-12-18. Supersedes every earlier checkpoint in this file.

## What Lumen is

Lumen is the owner's private AI workspace.

- **Web app:** https://lumen-chat.web.app. Invite-only; Firebase project `the-model-router`. React + TypeScript + Vite in `src/`. Chat with free and bring-your-own-key models, documents, knowledge, GitHub coding. **Fixes only; new features go to the iPhone app.**
- **Native iPhone app:** SwiftUI, iOS 26+, in `ios/`. Bundle `io.github.seifonyx.lumen`. Unsigned IPA installed by the owner through **SideStore**. This is where active work happens.

Both share the same Google/Firebase account and Firestore data. The native app writes chats in the web's schema, keeping web-only fields.

## In progress: faster native CI (branch `ci/faster-shards`)

- **Goal:** the owner finds about 35–50 min per update far too slow. A one-Mac "keeper" like Vesper's was measured and **rejected for Lumen** (2026-12-18). Lumen's Mac jobs start within seconds, and its six Mac jobs run in parallel, so a keeper would take about 110 min. The account also has 5 concurrent Macs, and Vesper's keeper holds one around the clock.
- **Measured on run 50192084753:**
  - Shard setup took about 4 min: artifact download and unpack about 2 min, `brew install xcodegen` 1.8 min.
  - `xcodebuild test-without-building -project` re-resolved every Swift package for 3.75 min before the first test.
  - The tests themselves ran 777 s (sync) and 944 s (features).
- **Changed:** shards run the build's `.xctestrun`, so they skip XcodeGen and package resolution. See `test_command` in `ios/scripts/test_simulators.py`, plus `build.sh` and the workflow. The fixture is now seeded once.
- **Result on PR #166's first run (50200760565):** the `.xctestrun` path works on the hosted Mac.
  - About 4 min less per shard: no `brew install`, and 79 s instead of 3.75 min from xcodebuild start to the first test.
  - Test times are noisy: one test can differ 2x between runs.
  - That run also moved two tests between shards, which made it worse. Compare groups on the same iPhone size. That move is undone; the original split is balanced within noise.
- **Remaining overhead per shard:**
  - About 1.5 min of the first `xcodebuild -version` waiting while the simulator boots.
  - About 70 s for `npx firebase-tools` and the emulators.
  - About 50 s for seeding and `simctl list`, then about 60 s for `simctl install`.
- **The biggest variable is waiting for a Mac.** On 2026-12-18 one shard waited 26 min, and on the PR run another waited 21 min. The account has 5 concurrent macOS jobs, and Vesper's keeper holds one around the clock.
- **Next:** PR CI green on the exact head, then merge.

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
  - **Lumen is not installed yet**, neither standalone nor in LiveContainer.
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
- **Open PR:** faster native CI (`ci/faster-shards`).

## The phased plan (owner's)

Plan artifact: https://claude.ai/artifact/GRPpkuK6yMvdAaeFsCpom9

| Phase | What | Status |
|---|---|---|
| 0 | one app, honest state | done |
| 1 | iOS 26 shell | done (0.4.x) |
| 2 | daily-driver parity | done (0.5.x) |
| 3 | iPhone-only features | voice, Siri, notifications and widgets done (0.6.x). **Share extension not started.** Handoff to the web was deferred because the web can't open a chat from a link. |
| 4 | proposed: iPhone feedback round, then speed, offline and sync reliability; hands-free voice conversation; faster releases | not started (CI release reuse already done) |

## Next steps, in priority order

1. **Owner installs 0.6.3 into LiveContainer and tests it on the iPhone** (Claude can check over USB). Fix whatever they report first.
   - Mic dictation and Read aloud.
   - "Ask Lumen" via Siri.
   - Widgets and controls.
   - Leave the app mid-reply, then **tap the notification**. It should open that chat. CI could not test this tap: the simulator relaunched Lumen blank, and the test now returns the ordinary way. If Lumen opens blank on a real phone, the bug is in `ReplyNotifier.userNotificationCenter(_:didReceive:)` → `LumenRequests.openChat` → `RootView.openNotifiedChat()`.
2. **Phase 3, "Send to Lumen" share extension.** Share text, links and images into a new chat; follow the widget extension pattern (`ios/LumenWidgets`, shared code in `ios/Shared`, `project.yml` target, `package_ipa.py` validation). LiveContainer does not run app extensions, so widgets and this extension work only in a standalone install.
3. **Phase 4:**
   - Speed, offline and sync reliability: outbox, retry and cold start.
   - Hands-free voice conversation mode: dictation → send → read aloud → listen again.
   - Further CI trimming.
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
