import XCTest

@MainActor
final class LumenUITests: XCTestCase {
    private static var verifiedSimulatorInput = false
    private let app = XCUIApplication()
    private var composer: XCUIElement {
        app.descendants(matching: .any).matching(identifier: "messageComposer").firstMatch
    }

    private func launchCleanChat(_ extraArguments: [String] = []) {
        continueAfterFailure = false
        app.launchArguments = ["--lumen-integration", "--lumen-reset-qa", "--lumen-no-drag", "-AppleLanguages", "(en)", "-AppleLocale", "en_US"] + extraArguments
        app.launch()
        app.launchArguments.removeAll { $0 == "--lumen-reset-qa" }
        XCTAssertTrue(app.buttons["openSidebar"].waitForExistence(timeout: 10))
        if !Self.verifiedSimulatorInput {
            // On a fresh runtime, bootstatus may finish while Apple's boot overlay still swallows taps.
            // Require an observed response to input before starting the journeys, rather than sleeping.
            executionTimeAllowance = 600
            let deadline = Date().addingTimeInterval(300)
            while !app.buttons["openSettings"].exists && Date() < deadline {
                app.buttons["openSidebar"].tap()
                if app.buttons["openSettings"].waitForExistence(timeout: 5) { break }
            }
            XCTAssertTrue(app.buttons["openSettings"].exists, "The simulator did not become interactive after boot")
            closeSidebarByBackdrop()
            XCTAssertTrue(app.buttons["openSettings"].waitForNonExistence(timeout: 5))
            XCTAssertTrue(app.buttons["openSidebar"].isHittable)
            Self.verifiedSimulatorInput = true
        }
        newChat()
    }

    override func tearDown() {
        if (testRun?.failureCount ?? 0) > 0 {
            let screenshot = XCTAttachment(screenshot: XCUIScreen.main.screenshot())
            screenshot.name = "failure-screen"
            screenshot.lifetime = .keepAlways
            add(screenshot)
        }
        super.tearDown()
    }

    private func closeSidebarByBackdrop() {
        // Tap the visible, dimmed part of the chat beside the sidebar. Wait for the sidebar's own
        // content to go: the chat's openSidebar button exists underneath the whole time.
        let backdrop = app.buttons["closeSidebar"]
        // Settings sits at the top of every sidebar tab, so it shows the sidebar is open whichever tab is.
        let panel = app.buttons["openSettings"]
        XCTAssertTrue(backdrop.waitForExistence(timeout: 5))
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        // The dimmed chat slides right with the sidebar open: only its left edge is on screen.
        backdrop.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.5)).tap()
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5),
                      "Tapping the exposed chat must close the sidebar")
        XCTAssertTrue(app.buttons["openSidebar"].isHittable)
        XCTAssertFalse(app.buttons["openSettings"].exists)
    }

    private func verifySidebarEdgeSwipe() {
        // The sidebar follows the finger both ways, from anywhere on the screen (no handles).
        let panel = app.buttons["openSettings"]
        XCTAssertTrue(panel.waitForExistence(timeout: 5))
        XCTAssertFalse(app.buttons["sidebarDismissHandle"].exists, "No separate drag handle")
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.7, dy: 0.55))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.05, dy: 0.55)))
        XCTAssertTrue(panel.waitForNonExistence(timeout: 5), "Swiping left must close the sidebar")
        XCTAssertTrue(app.buttons["openSidebar"].isHittable)
        XCTAssertFalse(app.buttons["openSettings"].exists)
        app.coordinate(withNormalizedOffset: CGVector(dx: 0.2, dy: 0.55))
            .press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.9, dy: 0.55)))
        XCTAssertTrue(panel.waitForExistence(timeout: 5), "Swiping right on the chat must open the sidebar")
        XCTAssertTrue(app.buttons["openSettings"].isHittable)
        closeSidebarByBackdrop()
        XCTAssertFalse(app.buttons["sidebarEdgeHandle"].exists, "No visible edge tab on the chat")
    }

    private func openModelPicker(capture name: String? = nil) {
        // What answers sits in the composer, beside the +; tapping it opens the model tray halfway.
        let picker = app.buttons["chooseModel"]
        XCTAssertTrue(picker.waitForExistence(timeout: 5), "The composer must offer the model tray")
        picker.tap()
        XCTAssertTrue(app.navigationBars["Models"].waitForExistence(timeout: 5))
        if let name { capture(name) }
    }

    /// The tray has no Done: it closes like any sheet, by tapping the chat above it or dragging it down.
    private func closeModels() {
        let bar = app.navigationBars["Models"]
        for _ in 0..<3 where bar.exists {
            if bar.frame.minY > app.frame.height * 0.3 {
                app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.12)).tap()
            } else {
                let start = bar.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.1))
                start.press(forDuration: 0.05, thenDragTo: app.coordinate(withNormalizedOffset: CGVector(dx: 0.5, dy: 0.99)),
                            withVelocity: .fast, thenHoldForDuration: 0)
            }
            if bar.waitForNonExistence(timeout: 3) { return }
        }
        XCTAssertFalse(bar.exists, "Tapping above the tray or dragging it down must close it")
    }

    /// Scrolls the tray (pulling it up first) until a row exists: the list builds rows only as they come into view.
    private func reveal(_ element: XCUIElement) {
        for _ in 0..<6 where !clearOfSearch(element) {
            app.collectionViews.firstMatch.swipeUp()
            _ = element.waitForExistence(timeout: 1)
        }
    }

    /// On screen and above the search field at the tray's foot (XCTest counts a row under it as hittable).
    private func clearOfSearch(_ element: XCUIElement) -> Bool {
        guard element.exists, element.isHittable else { return false }
        let search = app.searchFields.firstMatch
        return !search.exists || element.frame.maxY <= search.frame.minY - 4
    }

    /// Opens a chat row's menu and picks from it. A press can land as a tap while the sidebar is still settling
    /// (after a sheet closes), which opens the chat instead: then open the sidebar and press again.
    private func chooseFromMenu(of row: XCUIElement, _ item: String) {
        for attempt in 0..<3 {
            if attempt > 0, !app.buttons["sidebarNewChat"].exists { openSidebar() }
            _ = row.waitForExistence(timeout: 5)
            row.press(forDuration: 1)
            let button = app.buttons[item]
            if button.waitForExistence(timeout: 3) { button.tap(); return }
        }
        XCTFail("A chat's menu must offer \(item)")
    }

    /// Taps a model in the list, scrolling it into view first: in the half-height sheet a row can sit
    /// beneath the floating search field.
    private func tapModel(_ model: XCUIElement) {
        if !model.waitForExistence(timeout: 5) { reveal(model) }
        XCTAssertTrue(model.waitForExistence(timeout: 5))
        reveal(model)
        // A tap while the list is still coasting from the swipe only stops it: tap again until the list closes.
        for _ in 0..<3 {
            model.tap()
            if app.navigationBars["Models"].waitForNonExistence(timeout: 3) { return }
        }
        XCTFail("Choosing a model must close the model list")
    }

    private func dismissKeyboardByTappingTheConversation() {
        // No keyboard button: tapping the conversation (or dragging it down) puts the keyboard away.
        // (A point in the window, just below the bar: "the first scroll view" can be the keyboard's own
        // suggestion strip, and tapping that types a word instead.)
        // Just under the top bar, which at the largest text sizes is all that's left above the chat bar.
        let window = app.windows.firstMatch
        let below = max(window.frame.height * 0.18, app.buttons["openSidebar"].frame.maxY + 24)
        window.coordinate(withNormalizedOffset: .zero).withOffset(CGVector(dx: window.frame.width / 2, dy: below)).tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5),
                      "Tapping the conversation must hide the keyboard")
    }

    private func newChat() {
        // An empty chat shows no New chat button: it is new already.
        guard app.buttons["newChat"].waitForExistence(timeout: 1) else { XCTAssertTrue(composer.waitForExistence(timeout: 3)); return }
        app.buttons["newChat"].tap()
        if app.buttons["Discard draft"].waitForExistence(timeout: 1) {
            app.buttons["Discard draft"].tap()
        }
        XCTAssertTrue(composer.waitForExistence(timeout: 3))
    }

    /// A chat row in the sidebar. The list builds only the rows on screen (it can hold hundreds of chats), so on a
    /// small iPhone the row may be further down: scroll until it is built, down first, then back up.
    private func sidebarRow(_ id: String, timeout: TimeInterval = 10) -> XCUIElement {
        let row = app.buttons[id]
        // With the sidebar open the chat is hidden from accessibility, so the sidebar's list is the scroll view.
        let list = app.scrollViews.firstMatch
        let deadline = Date().addingTimeInterval(timeout)
        var swipes = 0
        while Date() < deadline {
            if row.waitForExistence(timeout: 1.5) { break }
            guard list.exists else { continue }
            if swipes < 6 { list.swipeUp(velocity: .slow) } else { list.swipeDown(velocity: .slow) }
            swipes = (swipes + 1) % 12
        }
        return row
    }

    /// Opens the sidebar, tapping again if the first tap landed while a sheet was still closing.
    private func openSidebar() {
        // A sidebar still sliding shut (after a delete, say) moves the chat under the tap, which then lands on the
        // model name and opens the model list. Wait until it has gone and the chat has stopped moving.
        _ = app.buttons["sidebarNewChat"].waitForNonExistence(timeout: 3)
        let button = app.buttons["openSidebar"]
        var last = button.frame
        for _ in 0..<10 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
            if button.frame == last { break }
            last = button.frame
        }
        for _ in 0..<3 {
            app.buttons["openSidebar"].tap()
            if app.buttons["openSettings"].waitForExistence(timeout: 3) { waitForSidebarToSettle(); return }
        }
        XCTFail("The sidebar did not open")
    }

    /// The sidebar slides in with a spring; a touch-and-hold that starts while rows are still moving is
    /// cancelled by iOS and becomes a tap. Wait until the sidebar stops moving.
    private func waitForSidebarToSettle() {
        let row = app.buttons["openSettings"]
        var last = row.frame
        for _ in 0..<20 {
            RunLoop.current.run(until: Date().addingTimeInterval(0.15))
            let now = row.frame
            if now == last { return }
            last = now
        }
    }

    private func settings() {
        if !app.buttons["openSettings"].exists { openSidebar() }
        app.buttons["openSettings"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForExistence(timeout: 3))
    }

    private func appearance(_ name: String) {
        settings()
        app.segmentedControls.buttons[name].tap()
        app.buttons["Done"].tap()
        XCTAssertTrue(app.buttons["openSidebar"].waitForExistence(timeout: 3))
    }

    private func capture(_ name: String) {
        let attachment = XCTAttachment(screenshot: app.screenshot())
        attachment.name = name
        attachment.lifetime = .keepAlways
        add(attachment)
    }

    private func enterDraft(_ text: String) {
        composer.tap()
        // A busy runner can drop the first tap; one more brings the keyboard rather than failing the journey.
        if !app.keyboards.firstMatch.waitForExistence(timeout: 8) { composer.tap() }
        XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10),
                      "The software keyboard must be ready before typing")
        composer.typeText(text)
        // The simulator can still be delivering keystrokes when typeText returns; sending then would split the
        // message. Wait until the whole text is in the box.
        let deadline = Date().addingTimeInterval(5)
        while !((composer.value as? String) ?? "").hasSuffix(text) && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.1))
        }
    }

    func testDraftSurvivesWorkspaceNavigationAndRelaunch() {
        launchCleanChat()
        defer { app.terminate() }
        enterDraft("Keep this draft")
        app.buttons["openSidebar"].tap()
        app.buttons["sidebarSearchButton"].tap()
        XCTAssertTrue(app.navigationBars["Search"].waitForExistence(timeout: 3))
        app.navigationBars.buttons.element(boundBy: 0).tap()
        XCTAssertEqual(composer.value as? String, "Keep this draft")
        app.terminate()
        app.launch()
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        XCTAssertEqual(composer.value as? String, "Keep this draft")
    }

    func testNewChatKeepsAnIndependentDraftAndRestoresIt() {
        launchCleanChat()
        defer { app.terminate() }
        enterDraft("First independent draft")
        // A chat with only a draft has no New chat in its bar; the sidebar's starts another.
        app.buttons["openSidebar"].tap()
        app.buttons["sidebarNewChat"].tap()
        XCTAssertNotEqual(composer.value as? String, "First independent draft")
        enterDraft("Second independent draft")
        app.buttons["openSidebar"].tap()
        app.buttons["First independent draft"].tap()
        XCTAssertEqual(composer.value as? String, "First independent draft")
        capture("restored-conversation-draft")
        app.terminate(); app.launch()
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        XCTAssertEqual(composer.value as? String, "First independent draft")
        app.buttons["openSidebar"].tap()
        app.buttons["Second independent draft"].tap()
        XCTAssertEqual(composer.value as? String, "Second independent draft")
    }

    func testTemporaryConversationClearsOnLeavingAndNeverAppearsInHistory() {
        executionTimeAllowance = 180
        launchCleanChat()
        defer { app.terminate() }
        signInAndChooseModel()
        XCTAssertTrue(app.buttons["newTemporaryChat"].exists)
        app.buttons["newTemporaryChat"].tap()
        XCTAssertTrue(app.staticTexts["temporaryChatIndicator"].waitForExistence(timeout: 5))
        enterDraft("LUMEN_TEMPORARY_SECRET")
        app.buttons["sendMessage"].tap()
        XCTAssertTrue(app.staticTexts["A native streamed reply."].waitForExistence(timeout: 15))
        capture("temporary-conversation")
        app.buttons["newChat"].tap()
        XCTAssertTrue(app.alerts["Leave temporary chat?"].waitForExistence(timeout: 3))
        app.buttons["Cancel"].tap()
        XCTAssertTrue(app.staticTexts["LUMEN_TEMPORARY_SECRET"].exists)
        app.buttons["newChat"].tap(); app.buttons["Leave and clear"].tap()
        XCTAssertFalse(app.staticTexts["LUMEN_TEMPORARY_SECRET"].exists)
        app.terminate(); app.launch()
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["temporaryChatIndicator"].exists)
        app.buttons["openSidebar"].tap()
        XCTAssertFalse(app.buttons["LUMEN_TEMPORARY_SECRET"].exists)
        closeSidebarByBackdrop()
        settings()
        XCTAssertTrue(app.staticTexts["Up to date"].waitForExistence(timeout: 15))
    }

    func testComposerStaysAboveKeyboardAndDoesNotSubmitWithoutAModel() {
        launchCleanChat()
        defer { app.terminate() }
        XCTAssertTrue(app.buttons["attachFile"].exists, "The composer must show the plus button")
        XCTAssertTrue(app.buttons["talk"].exists, "An empty message box offers a spoken conversation in Send's place")
        XCTAssertTrue(app.buttons["chooseModel"].exists, "The composer must show what answers")
        XCTAssertFalse(app.buttons["hideKeyboard"].exists, "No separate keyboard button above the keyboard")
        enterDraft("A draft above the keyboard")
        let keyboard = app.keyboards.firstMatch
        XCTAssertTrue(keyboard.waitForExistence(timeout: 3))
        XCTAssertTrue(composer.isHittable)
        XCTAssertLessThanOrEqual(composer.frame.maxY, keyboard.frame.minY + 2)
        XCTAssertFalse(app.buttons["sendMessage"].isEnabled)
        XCTAssertEqual(app.tabBars.count, 0)
        capture("chat-keyboard")
        dismissKeyboardByTappingTheConversation()
        XCTAssertEqual(composer.value as? String, "A draft above the keyboard", "Hiding the keyboard keeps the draft")
    }

    func testNativeScreensInLightAndDark() {
        // Capture both themes and navigate every screen without XCTest killing
        // the journey during slower hosted simulator accessibility operations.
        executionTimeAllowance = 240
        launchCleanChat()
        defer { app.terminate() }
        for theme in ["Light", "Dark"] {
            appearance(theme)
            XCTAssertTrue(app.buttons["attachFile"].exists)
            XCTAssertTrue(app.buttons["talk"].exists)
            XCTAssertTrue(app.buttons["chooseModel"].exists)
            // The whole message box stays clear of the tabs under it.
            XCTAssertLessThanOrEqual(app.buttons["talk"].frame.maxY, app.buttons["tab-chat"].frame.minY - 6,
                                     "The message box must sit above the tab bar")
            capture("chat-\(theme.lowercased())")
            composer.tap()
            XCTAssertTrue(app.keyboards.firstMatch.waitForExistence(timeout: 10))
            capture("composer-focused-\(theme.lowercased())")
            dismissKeyboardByTappingTheConversation()
            openModelPicker(capture: "models-\(theme.lowercased())")
            app.collectionViews.firstMatch.swipeUp()
            capture("models-full-\(theme.lowercased())")
            closeModels()
            for tab in ["chat", "projects", "library"] {
                XCTAssertTrue(app.buttons["tab-" + tab].waitForExistence(timeout: 3), tab + " must be a tab at the foot of the screen")
            }
            app.buttons["openSidebar"].tap()
            XCTAssertTrue(app.buttons["sidebarNewChat"].waitForExistence(timeout: 3))
            capture("sidebar-\(theme.lowercased())")
            // Test the swipe once per theme, separately from startup and data journeys.
            verifySidebarEdgeSwipe()
            app.buttons["openSidebar"].tap()
            let newChatRow = app.buttons["sidebarNewChat"]
            XCTAssertTrue(newChatRow.waitForExistence(timeout: 5))
            XCTAssertTrue(app.buttons["sidebarSearchButton"].exists)
            // Nothing in the sidebar leads to a screen that isn't built yet; Providers lives in Settings.
            for placeholder in ["sidebar-projects", "sidebar-router", "sidebar-search", "sidebar-archive"] {
                XCTAssertFalse(app.buttons[placeholder].exists, placeholder + " must not be offered")
            }
            XCTAssertFalse(app.staticTexts["Coming in a later native update. Your existing web content stays in your account."].exists)
            XCTAssertFalse(app.buttons["sidebarCloseButton"].exists)
            XCTAssertTrue(newChatRow.isHittable)
            closeSidebarByBackdrop()
            settings()
            capture("settings-\(theme.lowercased())")
            app.buttons["Done"].tap()
        }
    }
    func testConnectProviderWithAValidKeyAndSend() {
        // Room for iOS's one-minute wait for the app to go idle, seen on CI runners.
        executionTimeAllowance = 240
        launchCleanChat()
        defer { app.terminate() }
        settings()
        app.buttons["providerSettings"].tap()
        app.buttons["provider-groq"].tap()
        let key = app.secureTextFields["apiKeyField"]
        XCTAssertTrue(key.waitForExistence(timeout: 5))
        key.tap()
        key.typeText("fixture-provider-key")
        app.buttons["connectProvider"].tap()
        if !app.staticTexts["Available models"].waitForExistence(timeout: 15) {
            capture("direct-provider-failure")
            XCTFail("Direct provider connection unavailable: " + app.debugDescription)
            return
        }
        capture("direct-provider-connected")
        app.navigationBars["Groq"].buttons["BackButton"].tap()
        app.navigationBars["Providers"].buttons["BackButton"].tap()
        app.navigationBars["Settings"].buttons["Done"].tap()
        openModelPicker()
        tapModel(app.buttons["model-groq-fixture-model"])
        XCTAssertNotEqual(app.buttons["chooseModel"].label, "Model: Not selected", "The title must name the chosen model")
        enterDraft("Manual provider check")
        app.buttons["sendMessage"].tap()
        XCTAssertTrue(app.keyboards.firstMatch.waitForNonExistence(timeout: 5), "Sending puts the keyboard away")
        XCTAssertTrue(app.staticTexts["A native streamed reply."].waitForExistence(timeout: 10))
        // As in the AI apps people know, a new question moves to the top of the screen and its reply writes
        // below it, instead of the screen following the end of the text.
        enterDraft("Pinned follow-up question")
        app.buttons["sendMessage"].tap()
        let question = app.staticTexts["Pinned follow-up question"]
        XCTAssertTrue(question.waitForExistence(timeout: 5))
        let deadline = Date().addingTimeInterval(6)
        while question.frame.minY >= app.frame.height * 0.35 && Date() < deadline {
            RunLoop.current.run(until: Date().addingTimeInterval(0.2))
        }
        XCTAssertLessThan(question.frame.minY, app.frame.height * 0.35,
                          "The sent message must be pinned near the top (at \(question.frame.minY) of \(app.frame.height))")
        XCTAssertTrue(app.buttons["Regenerate response"].firstMatch.waitForExistence(timeout: 15))
        XCTAssertFalse(app.buttons["scrollToLatest"].exists, "A short reply needs no Latest button")
        capture("direct-provider-reply")
    }

    private func signInAndChooseModel() {
        settings()
        let signIn = app.buttons["googleSignIn"]
        XCTAssertTrue(signIn.waitForExistence(timeout: 5))
        signIn.tap()
        XCTAssertTrue(app.staticTexts["Native QA"].waitForExistence(timeout: 15))
        app.buttons["Done"].tap()
        XCTAssertTrue(app.navigationBars["Settings"].waitForNonExistence(timeout: 10),
                      "Account setup must close before opening the model picker")
        openModelPicker()
        XCTAssertTrue(app.navigationBars["Models"].waitForExistence(timeout: 10),
                      "Model picker must be visible before checking imported account models")
        let model = app.buttons["model-groq-fixture-model"]
        let reload = app.buttons["Load account providers"]
        // Hosted Firestore/Auth emulators sometimes finish connecting just after login.
        // Retry the real account-key recovery action in a bounded window, and still fail
        // if the expected connected model never becomes available.
        let deadline = Date().addingTimeInterval(45)
        var reloads = 0
        while !model.exists && Date() < deadline {
            reveal(model)
            if model.exists { break }
            if reload.exists && reload.isEnabled && reloads < 2 {
                reload.tap()
                reloads += 1
            }
            if model.waitForExistence(timeout: 4) { break }
        }
        if !model.exists {
            capture("model-import-failure")
            XCTFail("Connected model unavailable after account sync and \(reloads) explicit refresh(es): " + app.debugDescription)
            return
        }
        tapModel(model)
        XCTAssertTrue(app.navigationBars["Models"].waitForNonExistence(timeout: 10),
                      "Selecting a model must close the picker")
    }

    func testAttachmentsPreviewRestoreAndSendActualTextAndImageBytes() {
        executionTimeAllowance = 240
        launchCleanChat()
        defer { app.terminate() }
        signInAndChooseModel()
        XCTAssertTrue(app.buttons["attachFile"].exists)
        XCTAssertFalse(app.staticTexts["Attach"].exists, "The plus button must not display an Attach label")
        app.buttons["attachFile"].tap()
        XCTAssertTrue(app.buttons["attachFixtureText"].waitForExistence(timeout: 5),
                      "Plus must expose files and photos menu actions")
        app.buttons["attachFixtureText"].tap()
        let preview = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "previewAttachment-")).firstMatch
        XCTAssertTrue(preview.waitForExistence(timeout: 10))
        preview.tap()
        XCTAssertTrue(app.staticTexts["NATIVE_ATTACHMENT_FILE_CONTENT"].waitForExistence(timeout: 5))
        capture("attachment-text-preview")
        app.buttons["Done"].tap()
        app.terminate(); app.launch()
        XCTAssertTrue(app.buttons["attachFile"].waitForExistence(timeout: 10))
        XCTAssertTrue(preview.exists)
        app.buttons["attachFile"].tap()
        XCTAssertTrue(app.buttons["attachFixturePhoto"].waitForExistence(timeout: 5))
        app.buttons["attachFixturePhoto"].tap()
        let chips = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "previewAttachment-"))
        XCTAssertTrue(chips.element(boundBy: 1).waitForExistence(timeout: 10))
        openModelPicker()
        tapModel(app.buttons["model-groq-meta-llama/llama-4-scout-17b-16e-instruct"])
        enterDraft("Review these native attachments")
        capture("attachment-composer")
        app.buttons["sendMessage"].tap()
        XCTAssertTrue(app.staticTexts["A native streamed reply."].waitForExistence(timeout: 15))
        // The Library gathers the files and photos from the chats.
        app.buttons["tab-library"].tap()
        XCTAssertTrue(app.navigationBars["Library"].waitForExistence(timeout: 5))
        let items = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH 'library-item-'"))
        XCTAssertTrue(items.firstMatch.waitForExistence(timeout: 5), "Sent files must appear in the Library")
        XCTAssertGreaterThanOrEqual(items.count, 2, "Both the text file and the photo")
        app.segmentedControls.buttons["Photos"].tap()
        XCTAssertEqual(items.count, 1, "Photos shows only the photo")
        capture("library")
        app.buttons["tab-chat"].tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        settings()
        XCTAssertTrue(app.staticTexts["Up to date"].waitForExistence(timeout: 20))
    }

    func testALongHistoryLoadsOlderAndSendsOnlyBoundedRecentContext() {
        executionTimeAllowance = 240
        launchCleanChat()
        defer { app.terminate() }
        signInAndChooseModel()
        app.buttons["openSidebar"].tap()
        let history = sidebarRow("history-long-fixture")
        XCTAssertTrue(history.exists); history.tap()
        // The history row is visible as soon as Firestore metadata arrives, but the
        // first 60 message documents load asynchronously. Wait for real page readiness.
        let older = app.buttons["loadEarlierMessages"]
        XCTAssertTrue(older.waitForExistence(timeout: 45), "The latest history page never became ready")
        let count = app.staticTexts["loadedMessageCount"]
        let firstPage = XCTNSPredicateExpectation(predicate: NSPredicate(format: "label MATCHES %@", #"60 of [0-9]+"#), object: count)
        XCTAssertEqual(XCTWaiter.wait(for: [firstPage], timeout: 15), .completed,
                       "The first history page must load 60 messages")
        let totalMessages = Int(count.label.components(separatedBy: " of ").last ?? "") ?? 0
        XCTAssertGreaterThanOrEqual(totalMessages, 180, "The long-history fixture must retain its 180 seeded messages")
        older.tap()
        let secondPage = XCTNSPredicateExpectation(
            predicate: NSPredicate(format: "label == %@", "120 of \(totalMessages)"), object: count)
        XCTAssertEqual(XCTWaiter.wait(for: [secondPage], timeout: 25), .completed)
        capture("long-conversation-page")
        enterDraft("NATIVE_LONG_FOLLOWUP")
        app.buttons["sendMessage"].tap()
        XCTAssertTrue(app.staticTexts["A native streamed reply."].waitForExistence(timeout: 15))
        XCTAssertTrue(app.staticTexts["boundedContextNotice"].exists)
        capture("long-conversation-bounded-context")
        app.terminate(); app.launch()
        XCTAssertTrue(composer.waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["NATIVE_LONG_FOLLOWUP"].waitForExistence(timeout: 15))
        settings(); XCTAssertTrue(app.staticTexts["Up to date"].waitForExistence(timeout: 20))
    }

    func testConnectedDeleteCleansTheCloudConversation() {
        // Room for iOS's one-minute wait for the app to go idle after a touch-and-hold menu, seen on CI runners.
        executionTimeAllowance = 240
        launchCleanChat()
        defer { app.terminate() }
        signInAndChooseModel()
        let target = app.buttons["history-delete-fixture"]
        // On the hosted compact simulator a touch-and-hold occasionally registers as a tap and opens the chat;
        // reopen the sidebar and hold again (the menu itself is what this test checks).
        for _ in 0..<3 {
            openSidebar()
            XCTAssertTrue(sidebarRow("history-delete-fixture", timeout: 30).exists, "The cloud chat list must load")
            target.press(forDuration: 1.2)
            if app.buttons["Delete chat"].waitForExistence(timeout: 3) { break }
        }
        app.buttons["Delete chat"].tap()
        XCTAssertTrue(app.alerts["Delete chat?"].waitForExistence(timeout: 3))
        capture("delete-confirmation")
        app.alerts.buttons["Delete"].tap()
        // Deleting closes the sidebar; wait until it has gone before opening Settings from it again.
        XCTAssertTrue(app.buttons["openSettings"].waitForNonExistence(timeout: 10))
        settings()
        XCTAssertTrue(app.staticTexts["Up to date"].waitForExistence(timeout: 15))
        app.buttons["Done"].tap()
        app.buttons["openSidebar"].tap()
        XCTAssertFalse(target.exists)
        capture("deleted-chat-history")
    }

    func testConnectedSendWebHistorySyncAndSignOut() {
        executionTimeAllowance = 180
        launchCleanChat()
        defer { app.terminate() }
        signInAndChooseModel()
        enterDraft("A native question")
        XCTAssertTrue(app.buttons["sendMessage"].isEnabled)
        app.buttons["sendMessage"].tap()
        XCTAssertTrue(app.staticTexts["A native streamed reply."].waitForExistence(timeout: 15))
        XCTAssertNotEqual(composer.value as? String, "A native question")
        capture("connected-reply")
        app.buttons["openSidebar"].tap()
        let webChat = sidebarRow("history-web-fixture")
        XCTAssertTrue(webChat.exists)
        webChat.tap()
        XCTAssertTrue(app.staticTexts["An existing web reply."].waitForExistence(timeout: 15))
        enterDraft("Native follow-up")
        app.buttons["sendMessage"].tap()
        XCTAssertTrue(app.staticTexts["A native streamed reply."].waitForExistence(timeout: 15))
        settings()
        XCTAssertTrue(app.staticTexts["Up to date"].waitForExistence(timeout: 15))
        app.buttons["Done"].tap()
        capture("web-history-with-native-reply")
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["openSidebar"].waitForExistence(timeout: 10))
        app.buttons["openSidebar"].tap()
        XCTAssertTrue(webChat.waitForExistence(timeout: 15))
        webChat.tap()
        XCTAssertTrue(app.staticTexts["Native follow-up"].waitForExistence(timeout: 15))
        settings()
        app.buttons["signOut"].tap()
        XCTAssertTrue(app.buttons["googleSignIn"].waitForExistence(timeout: 5))
        app.buttons["Done"].tap()
        app.buttons["openSidebar"].tap()
        XCTAssertFalse(webChat.exists, "Signed-out history must not expose the account's chats")
        capture("signed-out-private-history")
    }

    func testConnectedStopPersistsPartialReplyAfterRelaunch() {
        // Cold simulator process shutdown and restart can exceed XCTest's global
        // 120s limit. Preserve the real stop/relaunch assertions instead of
        // treating normal iOS process lifecycle work as a failed app test.
        executionTimeAllowance = 240
        launchCleanChat()
        defer { app.terminate() }
        signInAndChooseModel()
        enterDraft("Stop this reply")
        app.buttons["sendMessage"].tap()
        let partial = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Partial reply.")).firstMatch
        XCTAssertTrue(partial.waitForExistence(timeout: 10))
        app.buttons["stopStreaming"].tap()
        XCTAssertTrue(app.staticTexts["Stopped"].waitForExistence(timeout: 3))
        capture("stopped-reply")
        app.terminate()
        app.launch()
        XCTAssertTrue(app.buttons["openSidebar"].waitForExistence(timeout: 10))
        app.buttons["openSidebar"].tap()
        let history = app.buttons.matching(NSPredicate(format: "label CONTAINS %@", "Stop this reply")).firstMatch
        XCTAssertTrue(history.waitForExistence(timeout: 15))
        history.tap()
        XCTAssertTrue(app.staticTexts["Stopped"].waitForExistence(timeout: 10))
        XCTAssertTrue(partial.exists)
        XCTAssertFalse(app.buttons["stopStreaming"].exists)
    }

    func testEditRegenerateAndReturnToTheOriginalVersion() {
        executionTimeAllowance = 240
        launchCleanChat()
        defer { app.terminate() }
        signInAndChooseModel()
        app.buttons["openSidebar"].tap()
        let revision = sidebarRow("history-revision-fixture")
        XCTAssertTrue(revision.exists)
        revision.tap()
        XCTAssertTrue(app.staticTexts["A native streamed reply."].waitForExistence(timeout: 15))
        let edit = app.buttons["Edit message"].firstMatch
        let ready = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: edit)
        XCTAssertEqual(XCTWaiter.wait(for: [ready], timeout: 20), .completed)
        edit.tap()
        let editor = app.textViews["editedPrompt"]
        XCTAssertTrue(editor.waitForExistence(timeout: 5))
        editor.coordinate(withNormalizedOffset: CGVector(dx: 0.95, dy: 0.08)).tap()
        editor.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "Original revision question".count))
        editor.typeText("Edited revision question")
        app.buttons["sendEditedPrompt"].tap()
        XCTAssertTrue(app.staticTexts["Edited revision question"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["A native streamed reply."].waitForExistence(timeout: 15))
        capture("edited-conversation")
        let regenerate = app.buttons["Regenerate response"].firstMatch
        let synced = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: regenerate)
        XCTAssertEqual(XCTWaiter.wait(for: [synced], timeout: 20), .completed)
        regenerate.tap()
        XCTAssertTrue(app.staticTexts["A native streamed reply."].waitForExistence(timeout: 15))
        if app.keyboards.firstMatch.exists { dismissKeyboardByTappingTheConversation() }
        let versions = app.buttons["conversationVersions"]
        XCTAssertTrue(versions.waitForExistence(timeout: 10))
        let done = XCTNSPredicateExpectation(predicate: NSPredicate(format: "enabled == true"), object: versions)
        XCTAssertEqual(XCTWaiter.wait(for: [done], timeout: 20), .completed)
        XCTAssertEqual(versions.label, "Version 3 of 3")
        capture("message-versions-switcher")
        versions.tap()
        let originalVersion = app.buttons.matching(
            NSPredicate(format: "label CONTAINS %@", "Version 1 · Original")
        ).firstMatch
        XCTAssertTrue(originalVersion.waitForExistence(timeout: 10),
                      "The versions list must offer the original after edit and regeneration")
        originalVersion.tap()
        XCTAssertTrue(app.staticTexts["Original revision question"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.staticTexts["Edited revision question"].exists)
        XCTAssertFalse(app.buttons["versionPrevious"].isEnabled, "The first version has nothing before it")
        capture("message-versions-original")
        // The arrows step through versions in place.
        app.buttons["versionNext"].tap()
        XCTAssertTrue(app.staticTexts["Edited revision question"].waitForExistence(timeout: 10))
        XCTAssertEqual(app.buttons["conversationVersions"].label, "Version 2 of 3")
        settings()
        XCTAssertTrue(app.staticTexts["Up to date"].waitForExistence(timeout: 15))
    }

    func testHistoryRenamePinArchiveAndSearchCachedMessages() {
        // Room for iOS's one-minute wait for the app to go idle after a touch-and-hold menu, seen on CI runners.
        executionTimeAllowance = 360
        launchCleanChat()
        defer { app.terminate() }
        signInAndChooseModel()
        app.buttons["openSidebar"].tap()
        let row = sidebarRow("history-metadata-fixture")
        XCTAssertTrue(row.exists)
        row.tap()
        // Firestore message documents may arrive after their chat metadata on a
        // cold iOS simulator. Wait for the actual message, not merely the sidebar
        // row that appears when metadata is received.
        XCTAssertTrue(app.staticTexts["Recovery notes from last winter"].waitForExistence(timeout: 60),
                      "Opening a synced chat must eventually load its message documents")
        app.buttons["openSidebar"].tap()
        chooseFromMenu(of: row, "Rename")
        let name = app.textFields["conversationName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.coordinate(withNormalizedOffset: CGVector(dx: 0.97, dy: 0.5)).tap()
        name.typeText(String(repeating: XCUIKeyboardKey.delete.rawValue, count: "History management fixture".count))
        name.typeText("Renamed training chat")
        app.buttons["saveConversationName"].tap()
        XCTAssertTrue(app.staticTexts["Renamed training chat"].waitForExistence(timeout: 5))
        _ = app.textFields["conversationName"].waitForNonExistence(timeout: 5)
        chooseFromMenu(of: row, "Pin")
        // Sections: make one from a chat's menu, which moves the chat into it; fold it away and back.
        chooseFromMenu(of: row, "Move to section")
        app.buttons["New section…"].tap()
        let sectionName = app.textFields["sectionName"]
        XCTAssertTrue(sectionName.waitForExistence(timeout: 5))
        sectionName.typeText("Training")
        app.buttons["saveSection"].tap()
        let section = app.buttons.matching(NSPredicate(format: "identifier BEGINSWITH %@", "section-")).firstMatch
        XCTAssertTrue(section.waitForExistence(timeout: 5))
        XCTAssertEqual(section.label, "Training, 1 chat")
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        capture("sidebar-sections")
        section.tap()
        XCTAssertTrue(row.waitForNonExistence(timeout: 5), "A folded section hides its chats")
        section.tap()
        XCTAssertTrue(row.waitForExistence(timeout: 5))
        chooseFromMenu(of: row, "Archive")
        XCTAssertTrue(row.waitForNonExistence(timeout: 5))
        app.buttons["sidebarSearchButton"].tap()
        XCTAssertTrue(app.navigationBars["Search"].waitForExistence(timeout: 5))
        app.segmentedControls.buttons["Archived"].tap()
        XCTAssertTrue(app.navigationBars["Archived chats"].waitForExistence(timeout: 5))
        let result = app.buttons["search-chat-metadata-fixture"]
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        capture("archived-and-renamed-chat")
        result.press(forDuration: 1)
        app.buttons["Unarchive"].tap()
        app.segmentedControls.buttons["Chats"].tap()
        let search = app.searchFields.firstMatch
        search.tap()
        search.typeText("winter")
        XCTAssertTrue(result.waitForExistence(timeout: 5))
        capture("history-message-search")
        result.tap()
        XCTAssertTrue(app.staticTexts["Recovery notes from last winter"].waitForExistence(timeout: 5))
        settings()
        XCTAssertTrue(app.staticTexts["Up to date"].waitForExistence(timeout: 20))
    }

    func testLargestTextSizeKeepsEveryChatControlUsable() {
        // Accessibility text sizes: the chat bar, its buttons and the sidebar must stay on screen and tappable.
        executionTimeAllowance = 240
        launchCleanChat(["-UIPreferredContentSizeCategoryName", "UICTContentSizeCategoryAccessibilityXXL"])
        defer { app.terminate() }
        for control in ["attachFile", "talk", "chooseModel", "newTemporaryChat", "openSidebar"] {
            XCTAssertTrue(app.buttons[control].isHittable, control + " must stay tappable at the largest text size")
        }
        XCTAssertTrue(composer.isHittable)
        capture("largest-text-chat")
        enterDraft("A longer question that wraps across several lines at the largest text size")
        let keyboard = app.keyboards.firstMatch
        XCTAssertLessThanOrEqual(composer.frame.maxY, keyboard.frame.minY + 2, "The chat bar stays above the keyboard")
        XCTAssertTrue(app.buttons["sendMessage"].isHittable)
        capture("largest-text-composer")
        dismissKeyboardByTappingTheConversation()
        app.buttons["openSidebar"].tap()
        XCTAssertTrue(app.buttons["sidebarNewChat"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["openSettings"].isHittable)
        capture("largest-text-sidebar")
        closeSidebarByBackdrop()
    }

    func testAccessibilityAuditOfTheMainScreens() throws {
        // Apple's own audit: every control has a usable description and text follows the user's text size.
        executionTimeAllowance = 240
        launchCleanChat()
        defer { app.terminate() }
        // Text size is audited on Lumen's own screens (chat, sidebar); Settings, Providers and Models are standard
        // iOS lists whose text the system scales, and are audited for descriptions.
        func audit(_ screen: String, textSize: Bool = false) throws {
            let types: XCUIAccessibilityAuditType = textSize ? [.sufficientElementDescription, .dynamicType] : [.sufficientElementDescription]
            try app.performAccessibilityAudit(for: types) { issue in
                // System-owned chrome (keyboard, status bar) is not Lumen's to label.
                guard let element = issue.element else { return true }
                if element.elementType == .keyboard || element.elementType == .statusBar { return true }
                // iOS caps text in navigation bars at accessibility sizes, as in Apple's own apps; the model
                // title offers the Large Content Viewer instead (touch and hold).
                if issue.auditType == .dynamicType,
                   self.app.navigationBars.allElementsBoundByIndex.contains(where: { $0.frame.contains(element.frame) }) { return true }
                print("Accessibility issue on \(screen): \(issue.compactDescription) — \(element.debugDescription.prefix(200))")
                return false
            }
        }
        try audit("chat", textSize: true)
        app.buttons["openSidebar"].tap()
        XCTAssertTrue(app.buttons["sidebarNewChat"].waitForExistence(timeout: 5))
        try audit("sidebar", textSize: true)
        closeSidebarByBackdrop()
        settings()
        try audit("settings")
        app.buttons["providerSettings"].tap()
        XCTAssertTrue(app.navigationBars["Providers"].waitForExistence(timeout: 5))
        try audit("router")
        app.navigationBars["Providers"].buttons["BackButton"].tap()
        app.navigationBars["Settings"].buttons["Done"].tap()
        openModelPicker()
        XCTAssertTrue(app.navigationBars["Models"].waitForExistence(timeout: 5))
        try audit("models")
        closeModels()
    }

    func testProjectsSyncWithTheWeb() {
        // The web's projects appear here, a chat started in one carries its instructions to the provider, and a
        // project made on this iPhone is saved where the web keeps them (checked in the emulator afterwards).
        executionTimeAllowance = 240
        launchCleanChat()
        defer { app.terminate() }
        signInAndChooseModel()
        app.buttons["tab-projects"].tap()
        let project = app.buttons["project-fixture-project"]
        XCTAssertTrue(project.waitForExistence(timeout: 30), "The web project must appear in Projects")
        XCTAssertFalse(app.buttons["history-project-fixture-chat"].exists, "A project's chats are listed inside it")
        capture("projects")
        project.tap()
        XCTAssertTrue(app.navigationBars["Fixture project"].waitForExistence(timeout: 5))
        XCTAssertTrue(app.buttons["history-project-fixture-chat"].waitForExistence(timeout: 15))
        XCTAssertTrue(app.buttons["projectInstructions"].label.contains("PROJECT_FIXTURE_INSTRUCTIONS"))
        capture("project")
        app.buttons["projectNewChat"].tap()
        XCTAssertTrue(composer.waitForExistence(timeout: 5))
        enterDraft("NATIVE_PROJECT_QUESTION")
        app.buttons["sendMessage"].tap()
        XCTAssertTrue(app.staticTexts["A native streamed reply."].waitForExistence(timeout: 15))

        app.buttons["tab-projects"].tap()
        // Projects keeps the project you were in (its page has no tab bar); go back to the list.
        XCTAssertTrue(app.navigationBars["Fixture project"].waitForExistence(timeout: 5))
        app.navigationBars["Fixture project"].buttons.firstMatch.tap()
        app.buttons["projectsNewProject"].tap()
        let name = app.textFields["projectName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        name.tap()
        name.typeText("Native project")
        app.buttons["saveProject"].tap()
        XCTAssertTrue(app.navigationBars["Native project"].waitForExistence(timeout: 15), "A new project opens once saved")
        XCTAssertTrue(app.buttons["projectNewChat"].waitForExistence(timeout: 10))
        capture("project-created")
        app.navigationBars["Native project"].buttons.element(boundBy: 0).tap()
        settings()
        XCTAssertTrue(app.staticTexts["Up to date"].waitForExistence(timeout: 20))
    }

    func testAutoPicksAModelForEachMessageAndSaysWhy() {
        // Auto is the first choice in the model list; the reply says which model answered and why (and the
        // emulator check confirms it was saved in the web's per-message fields).
        executionTimeAllowance = 240
        launchCleanChat()
        defer { app.terminate() }
        signInAndChooseModel()
        openModelPicker()
        // Favourites is always one of the filters, and says how to add one while it's empty.
        app.buttons["modelFilter"].tap()
        let favouritesFilter = app.buttons["Favourites"]
        XCTAssertTrue(favouritesFilter.waitForExistence(timeout: 3), "Favourites must be a filter")
        favouritesFilter.tap()
        XCTAssertTrue(app.staticTexts["No favourites yet"].waitForExistence(timeout: 3))
        app.buttons["Show all models"].tap()
        let auto = app.buttons["model-auto"]
        XCTAssertTrue(auto.waitForExistence(timeout: 5), "Auto must be offered once a provider is connected")
        auto.tap()
        XCTAssertTrue(app.navigationBars["Models"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.buttons["chooseModel"].label, "Model: Auto")
        enterDraft("NATIVE_AUTO_QUESTION")
        app.buttons["sendMessage"].tap()
        XCTAssertTrue(app.staticTexts["A native streamed reply."].waitForExistence(timeout: 15))
        let answeredBy = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Answered by '")).firstMatch
        XCTAssertTrue(answeredBy.waitForExistence(timeout: 5), "The reply must say which model answered")
        XCTAssertTrue(answeredBy.label.hasPrefix("Answered by "), answeredBy.label)
        XCTAssertTrue(answeredBy.label.contains(":"), "Auto's reason must be given: " + answeredBy.label)
        capture("auto-reply")
        // A thinking model's reasoning shows apart from its answer, collapsed once the answer is in.
        enterDraft("THINK_FIXTURE what do you think?")
        app.buttons["sendMessage"].tap()
        // The reply row's identifier covers its children, so the toggle is found by what VoiceOver reads.
        let thought = app.buttons["Thought process"].firstMatch
        XCTAssertTrue(thought.waitForExistence(timeout: 20), "The reasoning must be shown, collapsed once the answer is in")
        XCTAssertEqual(thought.value as? String, "Hidden")
        thought.tap()
        let reasoning = app.staticTexts.matching(NSPredicate(format: "label CONTAINS 'Weighing the fixture question.'")).firstMatch
        // A tap as the reply settles (the scroll to its end) can land before the toggle is there to take it.
        if !reasoning.waitForExistence(timeout: 4), thought.value as? String == "Hidden" { thought.tap() }
        XCTAssertTrue(reasoning.waitForExistence(timeout: 5), "Opening it shows the reasoning")
        XCTAssertEqual(thought.value as? String, "Shown")
        capture("thinking-reply")

        // A layout: your own models in order, each the next one's fallback. Made in the tray, chosen like Auto,
        // and the reply names the layout.
        openModelPicker()
        let newLayout = app.buttons["newLayout"]
        XCTAssertTrue(newLayout.waitForExistence(timeout: 5), "The tray must offer a new layout beside Auto")
        newLayout.tap()
        let name = app.textFields["layoutName"]
        XCTAssertTrue(name.waitForExistence(timeout: 5))
        if !app.keyboards.firstMatch.waitForExistence(timeout: 2) { name.tap() }
        name.typeText("Coding")
        for model in ["fixture-model", "meta-llama/llama-4-scout-17b-16e-instruct"] {
            app.buttons["layoutAddModel"].tap()
            let pick = app.buttons["layoutPick-groq-" + model]
            XCTAssertTrue(pick.waitForExistence(timeout: 5), "Every connected model can join a layout")
            // The list opens inside the layout, and picking adds the model and closes it.
            pick.tap()
            XCTAssertTrue(pick.waitForNonExistence(timeout: 5), "Picking a model adds it and closes the list")
        }
        capture("layout-editor")
        app.buttons["saveLayout"].tap()
        let card = app.buttons["Coding layout"]
        XCTAssertTrue(card.waitForExistence(timeout: 5), "A saved layout appears beside Auto")
        capture("models-with-layout")
        card.tap()
        XCTAssertTrue(app.navigationBars["Models"].waitForNonExistence(timeout: 5))
        XCTAssertEqual(app.buttons["chooseModel"].label, "Model: Coding layout")
        enterDraft("NATIVE_LAYOUT_QUESTION")
        app.buttons["sendMessage"].tap()
        let byLayout = app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Answered by ' AND label CONTAINS 'Coding'")).firstMatch
        XCTAssertTrue(byLayout.waitForExistence(timeout: 20), "A layout's reply names the layout")
        capture("layout-reply")
        settings()
        XCTAssertTrue(app.staticTexts["Up to date"].waitForExistence(timeout: 20))
    }

    func testMemoryIsUsedAndRepliesCanSaveToIt() {
        // The account's memory and About you go with each message; a reply's hidden memory line is never shown,
        // becomes a saved memory (checked in the emulator), and appears in Settings, where memories can be managed.
        executionTimeAllowance = 240
        launchCleanChat()
        defer { app.terminate() }
        signInAndChooseModel()
        enterDraft("Please REMEMBER_THIS_FIXTURE")
        app.buttons["sendMessage"].tap()
        XCTAssertTrue(app.staticTexts.matching(NSPredicate(format: "label BEGINSWITH 'Noted for later.'")).firstMatch.waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts.matching(NSPredicate(format: "label CONTAINS '[['")).firstMatch.exists, "Memory lines are hidden")
        XCTAssertTrue(app.descendants(matching: .any)["memoryUpdated"].waitForExistence(timeout: 5), "The chat says Memory updated")
        capture("memory-updated")
        settings()
        app.buttons["personalizationSettings"].tap()
        XCTAssertTrue(app.navigationBars["Personalization"].waitForExistence(timeout: 5))
        // Saved memories are at the end of the page; rows below the screen exist only once scrolled to.
        let saved = app.staticTexts["Likes fixture tests"]
        for _ in 0..<5 where !saved.exists { app.swipeUp() }
        XCTAssertTrue(saved.waitForExistence(timeout: 15), "The saved memory is listed")
        XCTAssertTrue(app.staticTexts["Prefers metric units"].exists)
        capture("personalization")
        app.navigationBars["Personalization"].buttons.element(boundBy: 0).tap()
        app.navigationBars["Settings"].buttons["Done"].tap()
    }

    /// Opens a lumen:// link, accepting the system's "Open in Lumen?" prompt if the simulator shows one.
    private func openLink(_ link: String) {
        app.open(URL(string: link)!)
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        if springboard.buttons["Open"].waitForExistence(timeout: 2) { springboard.buttons["Open"].tap() }
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
    }

    private func waitForComposerText(_ text: String, _ message: String) {
        let deadline = Date().addingTimeInterval(8)
        while (composer.value as? String) != text && Date() < deadline { RunLoop.current.run(until: Date().addingTimeInterval(0.2)) }
        XCTAssertEqual(composer.value as? String, text, message)
    }

    func testTalkHoldsASpokenConversation() {
        // Send's place while the message is empty: Lumen listens (simulated), sends once you pause, and reads the
        // reply aloud.
        executionTimeAllowance = 180
        launchCleanChat(["--lumen-fake-voice"])
        defer { app.terminate() }
        signInAndChooseModel()
        let talk = app.buttons["talk"]
        XCTAssertTrue(talk.waitForExistence(timeout: 5))
        XCTAssertTrue(talk.isEnabled)
        talk.tap()
        let presence = app.buttons["talkPresence"]
        XCTAssertTrue(presence.waitForExistence(timeout: 5))
        XCTAssertTrue(app.staticTexts["Dictated fixture question"].waitForExistence(timeout: 8), "What you say shows as you speak")
        capture("talk-listening")
        let speaking = NSPredicate(format: "label == %@", "Speaking")
        expectation(for: speaking, evaluatedWith: presence)
        waitForExpectations(timeout: 20)
        capture("talk-speaking")
        app.buttons["pauseTalk"].tap()
        XCTAssertEqual(presence.label, "Paused")
        app.buttons["endTalk"].tap()
        XCTAssertTrue(app.staticTexts["A native streamed reply."].waitForExistence(timeout: 10), "The conversation stays in the chat")
        XCTAssertTrue(app.staticTexts["Dictated fixture question"].exists)
    }

    func testRepliesShowMathsDiagramsAndPages() {
        executionTimeAllowance = 300
        launchCleanChat()
        defer { app.terminate() }
        signInAndChooseModel()
        enterDraft("RICH_FIXTURE")
        app.buttons["sendMessage"].tap()
        XCTAssertTrue(app.staticTexts["That is all."].waitForExistence(timeout: 20))
        // The reply row's identifier covers its children, so they are found by what VoiceOver reads.
        XCTAssertTrue(app.images["a/b = √2"].firstMatch.waitForExistence(timeout: 5), "A formula on its own line is drawn")
        XCTAssertTrue(app.staticTexts["The area is π r²."].exists, "A formula in a sentence is read out with it")
        XCTAssertTrue(app.staticTexts["Swift"].exists, "A code block names its language")
        let diagram = app.buttons.matching(NSPredicate(format: "label BEGINSWITH 'Diagram: '")).firstMatch
        XCTAssertTrue(diagram.waitForExistence(timeout: 45), "The diagram is drawn, its label repaired")
        capture("rich-reply")
        let page = app.buttons["Fixture page, Web page"].firstMatch
        XCTAssertTrue(page.exists)
        if !page.isHittable { app.swipeUp() }
        capture("rich-reply-page")
        page.tap()
        let press = app.webViews.buttons["Press me"]
        XCTAssertTrue(press.waitForExistence(timeout: 15), "The page opens live")
        press.tap()
        XCTAssertTrue(app.webViews.buttons["Pressed"].waitForExistence(timeout: 5), "Its script runs")
        capture("page-preview")
        app.buttons["Code"].tap()
        XCTAssertTrue(app.staticTexts["HTML"].waitForExistence(timeout: 5))
        let close = app.buttons["Close"].firstMatch
        close.tap()
        XCTAssertTrue(page.waitForExistence(timeout: 5))
        for _ in 0..<3 where !diagram.isHittable { app.swipeDown() }
        diagram.tap()
        XCTAssertTrue(close.waitForExistence(timeout: 10))
        RunLoop.current.run(until: Date().addingTimeInterval(1))
        capture("diagram-preview")
        close.tap()
        XCTAssertTrue(close.waitForNonExistence(timeout: 5))
    }

    func testVoiceSiriAndLinksStartChats() {
        // Talk instead of typing (the simulator has no microphone, so the recogniser is simulated), hear a reply
        // read aloud, and start chats from a lumen:// link (fills in only) and Ask Lumen (sends; the emulator
        // check confirms what reached the provider).
        executionTimeAllowance = 300
        launchCleanChat(["--lumen-fake-voice"])
        defer { app.terminate() }
        signInAndChooseModel()
        let mic = app.buttons["dictate"]
        XCTAssertTrue(mic.waitForExistence(timeout: 5), "The message box offers voice input")
        XCTAssertEqual(mic.label, "Dictate")
        mic.tap()
        XCTAssertTrue(app.buttons["Stop dictation"].waitForExistence(timeout: 5), "Listening shows a stop control")
        waitForComposerText("Dictated fixture question", "What you say appears in the message")
        capture("dictation-listening")
        app.buttons["Stop dictation"].tap()
        XCTAssertTrue(app.buttons["Stop dictation"].waitForNonExistence(timeout: 5))
        app.buttons["sendMessage"].tap()
        XCTAssertTrue(app.staticTexts["Dictated fixture question"].waitForExistence(timeout: 10))
        XCTAssertTrue(app.staticTexts["A native streamed reply."].waitForExistence(timeout: 15))
        let read = app.buttons["Read aloud"].firstMatch
        XCTAssertTrue(read.waitForExistence(timeout: 10), "Replies can be read aloud")
        read.tap()
        let stop = app.buttons["Stop reading"].firstMatch
        XCTAssertTrue(stop.waitForExistence(timeout: 5))
        capture("read-aloud")
        stop.tap()
        XCTAssertTrue(app.buttons["Read aloud"].firstMatch.waitForExistence(timeout: 5))
        // A link opens a new chat with its message filled in, and waits for you to send it.
        openLink("lumen://new?prompt=From%20a%20link")
        waitForComposerText("From a link", "A link fills in a new chat's message")
        XCTAssertFalse(app.staticTexts["Dictated fixture question"].exists, "A link starts a new chat")
        XCTAssertTrue(app.buttons["sendMessage"].isEnabled)
        capture("link-new-chat")
        // Ask Lumen (Siri and Shortcuts) starts a new chat and sends the question.
        openLink("lumen://ask?prompt=Asked%20by%20Siri&send=1")
        XCTAssertTrue(app.staticTexts["Asked by Siri"].waitForExistence(timeout: 10), "Ask Lumen sends its question")
        XCTAssertTrue(app.staticTexts["A native streamed reply."].waitForExistence(timeout: 15))
        XCTAssertFalse(app.staticTexts["From a link"].exists)
        settings()
        XCTAssertTrue(app.staticTexts["Up to date"].waitForExistence(timeout: 20))
    }

    func testAReplyKeepsGoingAfterLeavingAndNotifiesWhenDone() {
        // As in the AI apps people know: leave Lumen while it writes, the reply finishes anyway, a notification
        // says so, and tapping it opens the chat with the whole reply.
        executionTimeAllowance = 300
        launchCleanChat(["--lumen-notify-test"])
        defer { app.terminate() }
        let springboard = XCUIApplication(bundleIdentifier: "com.apple.springboard")
        signInAndChooseModel()
        enterDraft("Stop by and notify me")
        app.buttons["sendMessage"].tap()
        // The first send asks permission to notify.
        let allow = springboard.buttons["Allow"]
        if allow.waitForExistence(timeout: 5) { allow.tap() }
        let partial = app.staticTexts.matching(NSPredicate(format: "label CONTAINS %@", "Partial reply.")).firstMatch
        XCTAssertTrue(partial.waitForExistence(timeout: 10))
        XCTAssertTrue(app.buttons["stopStreaming"].exists, "Still writing when we leave")
        XCUIDevice.shared.press(.home)
        let notification = springboard.descendants(matching: .any)
            .matching(NSPredicate(format: "label CONTAINS %@", "Partial reply.")).firstMatch
        // The banner shows for a few seconds; after that the notification waits in Notification Center.
        func openNotificationCenter() {
            springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.005))
                .press(forDuration: 0.1, thenDragTo: springboard.coordinate(withNormalizedOffset: CGVector(dx: 0.15, dy: 0.7)))
        }
        if !notification.waitForExistence(timeout: 30) { openNotificationCenter() }
        XCTAssertTrue(notification.waitForExistence(timeout: 10), "A notification says the reply is ready")
        // The notification carries the finished reply's words, so the reply finished while away. Come back the
        // ordinary way: the simulator's handling of a test's tap on a notification is unreliable (it can leave
        // Lumen relaunched and blank), so opening the chat from the notification is checked on a real iPhone.
        app.activate()
        XCTAssertTrue(app.wait(for: .runningForeground, timeout: 10))
        XCTAssertTrue(app.buttons["Regenerate response"].firstMatch.waitForExistence(timeout: 10), "The reply finished while away")
        XCTAssertFalse(app.staticTexts["Stopped"].exists, "Leaving did not stop the reply")
        capture("reply-finished-in-background")
        settings()
        let toggle = app.switches["replyNotificationsToggle"]
        for _ in 0..<3 where !toggle.exists { app.swipeUp() }
        XCTAssertTrue(toggle.exists, "Notifications can be turned off in Settings")
        for _ in 0..<3 where !app.staticTexts["Up to date"].exists { app.swipeDown() }
        XCTAssertTrue(app.staticTexts["Up to date"].waitForExistence(timeout: 20))
    }

    func testAnUpdateIsOfferedOnceAndInstallsInPlace() throws {
        // A newer version is offered by itself once, with What's New for every version since the one in use; Not Now
        // leaves it in Settings › About. Update there downloads it, checks its checksum, unpacks it and puts it in
        // place of a stand-in LiveContainer app folder, with LiveContainer's record carried over (checked inside the
        // app), then hands over to LiveContainer's list, which signs it on a real iPhone.
        executionTimeAllowance = 300
        launchCleanChat(["--lumen-update-test"])
        defer { app.terminate() }
        func containing(_ text: String) -> XCUIElement {
            app.descendants(matching: .any).matching(NSPredicate(format: "label CONTAINS %@", text)).firstMatch
        }
        func aboutRow(_ identifier: String) -> XCUIElement {
            let row = app.buttons[identifier]
            for _ in 0..<5 where !row.isHittable { app.swipeUp() }
            return row
        }
        // This launch only looked (the test chose no offer), and Settings shows what it found.
        settings()
        XCTAssertTrue(aboutRow("updateAvailable").waitForExistence(timeout: 20), "Settings › About shows the newer version")
        XCTAssertTrue(containing("Update to Lumen 99.0.0").exists)
        app.buttons["Done"].tap()

        // Offered by itself when Lumen opens, once.
        app.launchArguments.append("--lumen-update-offer")
        app.launch()
        XCTAssertTrue(app.buttons["installUpdate"].waitForExistence(timeout: 20), "The new version is offered when Lumen opens")
        XCTAssertTrue(containing("Lumen 99.0.0").exists)
        XCTAssertTrue(containing("What's New").exists)
        XCTAssertTrue(containing("FIXTURE_UPDATE_NOTE").exists, "The release's notes are shown")
        XCTAssertTrue(containing("Version 98.0.0").exists, "Every version since the one in use")
        capture("update-offer-light")
        try app.performAccessibilityAudit(for: [.sufficientElementDescription]) { issue in
            guard let element = issue.element else { return true }
            if element.elementType == .keyboard || element.elementType == .statusBar { return true }
            print("Accessibility issue on the update sheet: \(issue.compactDescription) — \(element.debugDescription.prefix(200))")
            return false
        }
        app.buttons["updateLater"].tap()
        XCTAssertTrue(app.buttons["installUpdate"].waitForNonExistence(timeout: 5))
        app.launch()
        XCTAssertTrue(app.buttons["openSidebar"].waitForExistence(timeout: 10))
        XCTAssertFalse(app.buttons["installUpdate"].waitForExistence(timeout: 5), "After Not Now it isn't offered again")

        // In Dark, from Settings › About: the update installs in place.
        appearance("Dark")
        settings()
        aboutRow("updateAvailable").tap()
        let install = app.buttons["installUpdate"]
        XCTAssertTrue(install.waitForExistence(timeout: 5))
        capture("update-offer-dark")
        install.tap()
        let finish = app.buttons["finishUpdate"]
        XCTAssertTrue(finish.waitForExistence(timeout: 30), "Downloaded, checked and put in place")
        XCTAssertTrue(containing("is in place").exists)
        XCTAssertFalse(containing("QA:").exists, "The stand-in app folder holds the new version and LiveContainer's record")
        capture("update-installed-dark")
        finish.tap()
        XCTAssertTrue(containing("Handed to LiveContainer.").waitForExistence(timeout: 5))
    }

    func testRejectedProviderKeyShowsErrorAndKeepsTheDraft() {
        // Room for a simulator that stalls on an animation (it waits up to a minute before carrying on).
        executionTimeAllowance = 240
        launchCleanChat()
        defer { app.terminate() }
        enterDraft("Keep my question")
        settings()
        app.buttons["providerSettings"].tap()
        app.buttons["provider-groq"].tap()
        let key = app.secureTextFields["apiKeyField"]
        XCTAssertTrue(key.waitForExistence(timeout: 5))
        key.tap()
        key.typeText("fixture-invalid-key")
        app.buttons["connectProvider"].tap()
        XCTAssertTrue(app.staticTexts["Groq didn't accept this API key. Check that it's complete and still active."].waitForExistence(timeout: 10))
        capture("provider-rejected-key")
        app.navigationBars["Groq"].buttons["BackButton"].tap()
        app.navigationBars["Providers"].buttons["BackButton"].tap()
        app.navigationBars["Settings"].buttons["Done"].tap()
        XCTAssertEqual(composer.value as? String, "Keep my question")
        XCTAssertFalse(app.buttons["sendMessage"].isEnabled)
    }

}
