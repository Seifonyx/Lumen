import SwiftUI
import LumenCore

struct ChatView: View {
    @Environment(\.lumenTabBarRoom) private var tabBarRoom
    @Bindable var composer: DraftState
    @Bindable var engine: ChatEngine
    @Bindable var connections: ProviderConnections
    @Bindable var sync: CloudChatSync
    var focused: FocusState<Bool>.Binding
    @Binding var handoff: ComposerRequest?
    @Environment(Dictation.self) private var dictation
    @Environment(ReplyNotifier.self) private var notifier
    var chooseModel: () -> Void
    var selectVersion: (Conversation) -> Void
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.dynamicTypeSize) private var typeSize
    @State private var attachmentImporting = false
    @State private var deepResearch = false
    @State private var talking = false
    @State private var composerHeight: CGFloat = 110
    @State private var composerStackHeight: CGFloat = 110
    @State private var olderAnchor: String?
    @State private var loadingOlder = false
    // Like the AI apps people know: sending puts your message at the top of the screen and the reply writes
    // itself below it, without the screen chasing the text. Once the reply is longer than the screen, you
    // scroll; "Latest" takes you to the end.
    @State private var pinnedID: String?
    @State private var viewportHeight: CGFloat = 0
    /// The tallest the conversation has been on screen (with the keyboard away). The room under a pinned question
    /// uses it, because sending happens while the keyboard is still open and the screen is short.
    @State private var pinRoom: CGFloat = 0
    @State private var tailHeight: CGFloat = 0
    @State private var atBottom = true
    @State private var pinScrollPending = false
    /// Keep the sent question at the top while the screen settles (the keyboard going away, the room under it being
    /// laid out), until you scroll yourself. A fixed time limit missed slower devices.
    @State private var pinHolds = false
    @ScaledMetric(relativeTo: .body) private var sendSize: CGFloat = 36
    /// The composer's round buttons grow with the text, up to a point: at the largest sizes their symbols still
    /// grow, but the bar keeps room for the conversation above it.
    private var buttonSize: CGFloat { min(sendSize, 50) }
    @State private var sends = 0
    @State private var memoryNoticeVisible = false
    @AppStorage("lumen.autoModel") private var autoModel = false
    @AppStorage("lumen.activeLayout") private var activeLayout = ""
    @AppStorage("lumen.layoutsJSON") private var layoutsText = ""
    // Kept up to date by ProviderConnections: working this out on every redraw stuttered with hundreds of models.
    private var connectedModels: [AIModel] { connections.usableModels }
    /// The layout answering, when one is chosen instead of Auto or a single model.
    private var layout: ModelLayout? {
        guard !autoModel, !activeLayout.isEmpty else { return nil }
        return ModelLayouts.decode(layoutsText).first { $0.id == activeLayout }
    }
    private var hasModel: Bool {
        if autoModel { return connectedModels.contains { $0.allowedInAuto } }
        if let layout { return !layout.available(in: connectedModels).isEmpty }
        return connections.key(for: engine.selectedModel) != nil
    }
    @State private var stops = 0
    @State private var editingMessage: ChatMessage?
    @State private var previewAttachment: ChatAttachment?
    /// Set while switching versions from the switcher, so the new version opens at the same spot, not at its end.
    @State private var versionAnchor = false
    @State private var editingAccount = ""
    @State private var editingConversation = ""
    private var versions: [Conversation] { engine.versions(for: engine.currentConversation.id) }
    private var canRevise: Bool { !engine.hasOlderMessages(chatID: engine.currentConversation.id) && !engine.isStreaming && engine.currentConversation.historyLoaded != false && connections.key(for: engine.selectedModel) != nil }
    private var composerAligned: Bool {
        composer.accountID == engine.accountID && composer.conversationID == engine.currentConversation.id && composer.isTemporary == engine.isTemporary
    }
    private var canSend: Bool { composerAligned && !attachmentImporting && composer.hasContent && hasModel && engine.currentConversation.historyLoaded != false }
    private var messages: [ChatMessage] { engine.currentConversation.messages }
    private var pinIndex: Int? { pinnedID.flatMap { id in messages.firstIndex { $0.id == id } } }
    /// Room under the pinned exchange so your message can reach the top of the screen; none once the reply fills it.
    private var pinSpace: CGFloat {
        guard pinIndex != nil else { return 0 }
        return max(0, max(pinRoom, viewportHeight) - tailHeight - 44)
    }

    // Split in two so the compiler can type-check it in reasonable time.
    var body: some View { presentations(conversation) }

    /// Where this chat's versions part ways, and the switcher's state there; nil with one version.
    private var versionChoice: VersionChoice? {
        let all = versions
        guard all.count > 1, let branch = engine.branchMessageID(for: engine.currentConversation.id) else { return nil }
        let index = all.firstIndex { $0.id == engine.currentConversation.id } ?? 0
        return VersionChoice(messageID: branch, index: index,
                             names: all.enumerated().map { versionName($0.offset, $0.element) },
                             disabled: engine.isStreaming) { target in
            guard all.indices.contains(target), target != index else { return }
            versionAnchor = true
            selectVersion(all[target])
        }
    }

    private var conversation: some View {
        let choice = versionChoice
        return ScrollViewReader { proxy in
            ScrollView {
                if messages.isEmpty && engine.currentConversation.historyLoaded != false {
                    // At least the visible height (centred), and taller, scrolling, at large text sizes.
                    emptyState
                        .frame(minHeight: max(0, viewportHeight - 1))
                        .contentShape(Rectangle())
                        .onTapGesture { focused.wrappedValue = false }
                } else {
                    LazyVStack(alignment: .leading, spacing: 26) {
                        if engine.currentConversation.historyLoaded == false {
                            HStack { ProgressView(); Text("Loading conversation…").foregroundStyle(.secondary) }
                        }
                        ForEach(pinIndex.map { Array(messages[..<$0]) } ?? messages) { message in
                            row(message, version: message.id == choice?.messageID ? choice : nil).id(message.id)
                        }
                        if let index = pinIndex {
                            VStack(alignment: .leading, spacing: 26) {
                                ForEach(Array(messages[index...])) { message in
                                    row(message, version: message.id == choice?.messageID ? choice : nil).id(message.id)
                                }
                            }
                            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { height in
                                tailHeight = height
                                // Once the room under the question is laid out, put the question at the top.
                                if pinScrollPending, let id = pinnedID {
                                    pinScrollPending = false
                                    Task { @MainActor in
                                        await Task.yield()
                                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { proxy.scrollTo(id, anchor: .top) }
                                    }
                                }
                            }
                        }
                        // The end of the last message: "Latest" shows only while this is off screen.
                        Color.clear.frame(height: 1)
                            .onScrollVisibilityChange(threshold: 0.01) { visible in atBottom = visible }
                        Color.clear.frame(height: max(1, pinSpace)).id("conversationBottom")
                    }
                    .padding(.horizontal, 20)
                    .padding(.top, 14)
                    .padding(.bottom, 8)
                    .contentShape(Rectangle())
                    .simultaneousGesture(TapGesture().onEnded { focused.wrappedValue = false })
                }
            }
            .scrollDismissesKeyboard(.interactively)
            .background(LumenPalette.canvas)
            .onScrollPhaseChange { _, phase in if phase != .idle { AppDiagnostics.motion() } }
            .onScrollGeometryChange(for: CGFloat.self) { geometry in
                geometry.containerSize.height - geometry.contentInsets.top - geometry.contentInsets.bottom
            } action: { _, height in
                viewportHeight = height
                pinRoom = max(pinRoom, height)
                // The keyboard went away after sending: once the taller screen is laid out, re-pin.
                repin(proxy)
            }
            .onChange(of: pinSpace) { _, _ in repin(proxy) }
            .onScrollPhaseChange { _, phase in if phase == .interacting { pinHolds = false } }
            .safeAreaInset(edge: .top, spacing: 0) { topBar }
            .overlay(alignment: .bottom) {
                if !atBottom && !messages.isEmpty {
                    Button {
                        pinHolds = false
                        withAnimation(reduceMotion ? nil : .smooth(duration: 0.3)) { proxy.scrollTo("conversationBottom", anchor: .bottom) }
                    } label: {
                        Image(systemName: "arrow.down")
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(LumenPalette.ink)
                            .frame(width: sendSize + 6, height: sendSize + 6)
                            .glassEffect(.regular.interactive(), in: .circle)
                            .frame(minWidth: 44, minHeight: 44)
                    }
                    .buttonStyle(.plain)
                    .accessibilityLabel("Latest")
                    .accessibilityHint("Scrolls to the end of the conversation")
                    .accessibilityIdentifier("scrollToLatest")
                    .padding(.bottom, 8)
                    .transition(.opacity.combined(with: .scale(scale: 0.85)))
                }
            }
            .animation(reduceMotion ? nil : .snappy(duration: 0.2), value: atBottom)
            .onAppear { scrollToEnd(proxy) }
            .onChange(of: messages.first?.id) { _, _ in
                if let anchor = olderAnchor { proxy.scrollTo(anchor, anchor: .top) }
                olderAnchor = nil; loadingOlder = false
            }
            .onChange(of: engine.currentConversation.id) { _, _ in conversationChanged(proxy) }
            .onChange(of: engine.isStreaming) { _, streaming in if streaming { pinQuestion(proxy) } }
            .onChange(of: messages.count) { _, _ in
                // A conversation that opened or loaded its history starts at its end; a reply in progress stays put.
                guard !loadingOlder, pinnedID == nil, !engine.isStreaming else { return }
                scrollToEnd(proxy)
            }
        }
        .safeAreaInset(edge: .bottom, spacing: 0) {
            VStack(spacing: 8) {
                notices
                composerBar
                    .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerHeight = $0 }
            }
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { composerStackHeight = $0 }
            .padding(.horizontal, 12)
            .padding(.top, 6)
            // Above the tab bar when it's there (it brings its own spacing).
            .padding(.bottom, tabBarRoom > 0 ? tabBarRoom : 8)
            .background {
                // Frosted glass from halfway down the message box to the screen's edge: the conversation scrolls
                // on under the box and the tabs, blurred, and the box keeps its whole outline and shadow.
                if tabBarRoom > 0 {
                    LumenGlassBackdrop()
                        .padding(.top, max(0, 6 + composerStackHeight - composerHeight / 2 - LumenGlassBackdrop.fade))
                        .ignoresSafeArea(edges: .bottom)
                }
            }
        }
        .overlay(alignment: .top) {
            if memoryNoticeVisible {
                Label("Memory updated", systemImage: "brain.head.profile")
                    .font(.footnote.weight(.semibold))
                    .padding(.horizontal, 14)
                    .padding(.vertical, 8)
                    .glassEffect(.regular, in: .capsule)
                    .padding(.top, 8)
                    .transition(.move(edge: .top).combined(with: .opacity))
                    .accessibilityIdentifier("memoryUpdated")
            }
        }
        .onChange(of: engine.memoryUpdates) { _, _ in
            withAnimation(reduceMotion ? nil : .snappy) { memoryNoticeVisible = true }
            Task { @MainActor in
                try? await Task.sleep(for: .seconds(3))
                withAnimation(reduceMotion ? nil : .snappy) { memoryNoticeVisible = false }
            }
        }
    }

    private func presentations(_ content: some View) -> some View {
        content
        .sensoryFeedback(.impact(weight: .light), trigger: sends)
        .sensoryFeedback(.impact(weight: .light, intensity: 0.6), trigger: dictation.changes)
        .onChange(of: handoff) { _, next in if next != nil { takeHandoff() } }
        .onAppear { takeHandoff() }
        .sensoryFeedback(.impact(weight: .medium), trigger: stops)
        .sheet(item: $editingMessage) { message in
            EditMessageSheet(message: message) { text in
                guard engine.accountID == editingAccount, engine.currentConversation.id == editingConversation,
                      let key = connections.key(for: engine.selectedModel) else { return false }
                return engine.editAndResend(messageID: message.id, text: text, apiKey: key) != nil
            }
        }
        .sheet(item: $previewAttachment) { AttachmentPreview(file: $0) }
        .fullScreenCover(isPresented: $talking) {
            TalkView(engine: engine) { words in
                guard composerAligned, !engine.isStreaming else { return false }
                composer.draft = words
                send()
                return engine.isStreaming || engine.currentConversation.messages.last?.role == .assistant
            }
        }
        .onChange(of: engine.accountID) { _, _ in
            editingMessage = nil; previewAttachment = nil; versionAnchor = false
        }
        .onChange(of: engine.currentConversation.id) { _, _ in
            editingMessage = nil; previewAttachment = nil
        }
    }

    private func versionName(_ index: Int, _ chat: Conversation) -> String {
        "Version \(index + 1) · " + (chat.revisionLabel ?? "Original")
    }

    private func row(_ message: ChatMessage, version: VersionChoice?) -> some View {
        MessageRow(message: message, canRevise: canRevise, version: version,
                   modelName: message.modelID.map { id in connections.model(id: id)?.name ?? id }, edit: {
            editingAccount = engine.accountID
            editingConversation = engine.currentConversation.id
            editingMessage = message
        }, regenerate: {
            guard let key = connections.key(for: engine.selectedModel) else { return }
            _ = engine.regenerate(messageID: message.id, apiKey: key)
        }, openAttachment: { file in
            if file.kind == .text { previewAttachment = file }
            else { do { previewAttachment = try engine.attachment(id: file.id) } catch { engine.errorMessage = error.localizedDescription } }
        }, madeImage: { file in (try? engine.attachment(id: file.id))?.data.flatMap { UIImage(data: $0) } })
    }

    private func conversationChanged(_ proxy: ScrollViewProxy) {
        dictation.stop()
        pinnedID = nil; pinHolds = false; pinScrollPending = false; olderAnchor = nil; loadingOlder = false; atBottom = true
        // A version picked from the switcher opens where the versions part ways, so the switcher stays under your finger.
        if versionAnchor, let branch = engine.branchMessageID(for: engine.currentConversation.id) {
            versionAnchor = false
            Task { @MainActor in
                await Task.yield()
                proxy.scrollTo(branch, anchor: .center)
            }
            return
        }
        versionAnchor = false
        scrollToEnd(proxy)
    }

    /// Send, regenerate and edit all start a reply: put the question it answers at the top.
    private func pinQuestion(_ proxy: ScrollViewProxy) {
        guard let question = messages.last(where: { $0.role == .user }) else { return }
        pinHolds = true
        pinnedID = question.id
        pinScrollPending = true
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(40))
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.35)) { proxy.scrollTo(question.id, anchor: .top) }
            // And again once the keyboard has finished going away (about a third of a second).
            try? await Task.sleep(for: .milliseconds(450))
            guard pinHolds, pinnedID == question.id else { return }
            withAnimation(reduceMotion ? nil : .smooth(duration: 0.25)) { proxy.scrollTo(question.id, anchor: .top) }
        }
    }

    /// After the layout settles, put the pinned question back at the top (no animation: it's already nearly there).
    private func repin(_ proxy: ScrollViewProxy) {
        guard pinHolds, let id = pinnedID else { return }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(60))
            guard pinHolds, pinnedID == id else { return }
            proxy.scrollTo(id, anchor: .top)
        }
    }

    private func scrollToEnd(_ proxy: ScrollViewProxy) {
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(30))
            proxy.scrollTo("conversationBottom", anchor: .bottom)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 14) {
            Image("LumenMark")
                .resizable().scaledToFit().frame(width: 30, height: 42)
                .accessibilityHidden(true)
            Text("How can I help?")
                .font(.system(.title2, design: .default, weight: .semibold))
                .foregroundStyle(LumenPalette.ink)
            if !hasModel {
                Text("Connect a provider in Settings › Providers, then choose a model.")
                    .font(.subheadline)
                    .foregroundStyle(LumenPalette.muted)
                Button("Choose a model", action: chooseModel)
                    .font(.subheadline.weight(.semibold))
                    .foregroundStyle(LumenPalette.ink)
                    .frame(minHeight: 44)
                    .accessibilityIdentifier("emptyChooseModel")
            }
        }
        .multilineTextAlignment(.center)
        .padding(32)
        .frame(maxWidth: .infinity)
    }

    @ViewBuilder private var topBar: some View {
        let older = engine.currentConversation.historyLoaded == true && engine.hasOlderMessages(chatID: engine.currentConversation.id)
        if older {
            HStack(spacing: 12) {
                if older {
                    Button("Load earlier messages") {
                        loadingOlder = true; olderAnchor = messages.first?.id
                        Task { await sync.loadMessages(chatID: engine.currentConversation.id, older: true) }
                    }
                    .disabled(engine.isStreaming || sync.isLoadingMessages(chatID: engine.currentConversation.id))
                    .accessibilityIdentifier("loadEarlierMessages")
                    if sync.isLoadingMessages(chatID: engine.currentConversation.id) { ProgressView() }
                    Text("\(messages.count) of \(engine.currentConversation.remoteMessageIDs?.count ?? 0)")
                        .foregroundStyle(.secondary).accessibilityIdentifier("loadedMessageCount")
                }
                Spacer(minLength: 0)
            }
            .font(.caption.weight(.medium))
            .padding(.horizontal, 16)
        }
    }

    @ViewBuilder private var notices: some View {
        if engine.contextOmittedMessageCount > 0 {
            Text("Reply context uses recent messages. Earlier messages stay in your history.")
                .font(.caption2).foregroundStyle(.secondary).accessibilityIdentifier("boundedContextNotice")
        }
        if engine.contextOmittedAttachmentCount > 0 {
            Text("\(engine.contextOmittedAttachmentCount) earlier file(s) unavailable or unsupported on this iPhone were omitted from the last reply. Message text was kept.")
                .font(.caption2).foregroundStyle(.secondary).accessibilityIdentifier("historicalAttachmentsOmittedNotice")
        }
        if engine.isTemporary {
            VStack(spacing: 2) {
                Label("Temporary · Not saved to history", systemImage: "eye.slash")
                    .font(.footnote.weight(.semibold))
                    .foregroundStyle(LumenPalette.ink)
                    .accessibilityIdentifier("temporaryChatIndicator")
                Text("Your AI provider still receives these messages.").font(.caption2).foregroundStyle(.secondary)
            }
        }
        if let error = dictation.errorMessage {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "mic.slash").accessibilityHidden(true)
                Text(error).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                Button("Dismiss", systemImage: "xmark") { dictation.errorMessage = nil }
                    .labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44)
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .rect(cornerRadius: LumenRadius.card, style: .continuous))
            .accessibilityIdentifier("dictationError")
        }
        if let error = composer.errorMessage ?? engine.errorMessage ?? sync.errorMessage {
            HStack(alignment: .top, spacing: 10) {
                Image(systemName: "exclamationmark.circle").accessibilityHidden(true)
                Text(error).font(.footnote).frame(maxWidth: .infinity, alignment: .leading)
                if composer.errorMessage != nil { Button("Retry") { _ = composer.save() }.font(.footnote.weight(.semibold)) }
                else if sync.errorMessage != nil { Button("Retry") { sync.retry() }.font(.footnote.weight(.semibold)) }
                else { Button("Dismiss", systemImage: "xmark") { engine.errorMessage = nil }.labelStyle(.iconOnly).frame(minWidth: 44, minHeight: 44) }
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .glassEffect(.regular, in: .rect(cornerRadius: LumenRadius.card, style: .continuous))
            .accessibilityIdentifier("chatError")
        }
    }

    private var composerBar: some View {
        // A solid surface, not glass: the message on top, and under it + for photos and files, what answers
        // (Auto, a layout or a model), the microphone, and Send (Stop while a reply is written).
        ComposerAttachments(composer: composer, engine: engine, importing: $attachmentImporting, research: $deepResearch) {
            TextField(dictation.state == .listening ? "Listening…" : "Message Lumen", text: Binding(get: { composerAligned ? composer.draft : "" }, set: { if composerAligned { composer.draft = $0 } }), axis: .vertical)
                .disabled(!composerAligned)
                // At accessibility text sizes a couple of lines already fill the screen: the bar stops growing
                // at two and scrolls inside, so the conversation stays visible above the tools row.
                .lineLimit(typeSize.isAccessibilitySize ? 1...2 : 1...8)
                .font(.body)
                .focused(focused)
                .onChange(of: focused.wrappedValue) { _, isFocused in if isFocused { warmConnections() } }
                .padding(.horizontal, 8)
                .padding(.top, 12)
                .padding(.bottom, 4)
                .accessibilityLabel("Message Lumen")
                .accessibilityIdentifier("messageComposer")
                .frame(minHeight: 44)
                .frame(maxWidth: .infinity, alignment: .leading)
        } controls: {
            modelChip
            Spacer(minLength: 0)
            // As in the AI apps people know: the microphone while the message is empty (or you're talking),
            // and Send once there's something to send. This also keeps the message wide at large text sizes.
            if !engine.isStreaming && (composer.draft.isEmpty || dictation.isActive) { microphone }
            if engine.isStreaming {
                Button {
                    stops += 1
                    engine.stopStreaming()
                } label: {
                    Image(systemName: "stop.fill")
                        .font(.caption.weight(.bold))
                        .foregroundStyle(LumenPalette.canvas)
                        .frame(width: buttonSize, height: buttonSize)
                        .background(LumenPalette.ink, in: Circle())
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .accessibilityLabel("Stop")
                .accessibilityIdentifier("stopStreaming")
            } else if !composer.hasContent && !dictation.isActive {
                talkButton
            } else {
                Button(action: send) {
                    Image(systemName: "arrow.up")
                        .font(.callout.weight(.semibold))
                        .foregroundStyle(canSend ? LumenPalette.accentOnFill : LumenPalette.muted)
                        .frame(width: buttonSize, height: buttonSize)
                        // Lumen's colour, kept for the one button a chat is for.
                        .background(canSend ? LumenPalette.accent : LumenPalette.elevated, in: Circle())
                        .frame(minWidth: 44, minHeight: 44)
                }
                .buttonStyle(.plain)
                .disabled(!canSend)
                .keyboardShortcut(.return, modifiers: .command)
                .accessibilityLabel("Send")
                .accessibilityHint(canSend ? "Send message" : "Choose a connected model before sending.")
                .accessibilityIdentifier("sendMessage")
            }
        }
        // The round buttons sit 12 points in from the box's edge on every side, the same as its corners curve
        // around them (30 = 18 + 12), so they rest inside the box instead of pressing on its outline.
        .padding(.horizontal, 8)
        .padding(.bottom, 8)
        .background { ComposerSurface() }
    }

    /// What answers your messages, beside the +: tap for the model tray.
    private var modelChip: some View {
        let layout = self.layout
        let model = autoModel || layout != nil ? nil : engine.selectedModel
        // The chip's name drops catalogue details ("Instruct", dates); the full name is what VoiceOver reads.
        let title = autoModel ? "Auto" : layout?.name ?? model.map { ModelNames.short($0.name) } ?? "Choose a model"
        return Button(action: chooseModel) {
            HStack(spacing: 7) {
                if let model {
                    ProviderMark(id: model.providerId, name: model.providerName, size: 22)
                } else {
                    Image(systemName: autoModel ? "sparkles" : layout != nil ? "square.3.layers.3d" : "cpu")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(LumenPalette.ink)
                }
                // At accessibility sizes the name can't fit beside the other tools: the mark alone, with the name
                // in the Large Content Viewer and read by VoiceOver.
                if !typeSize.isAccessibilitySize {
                    Text(title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(LumenPalette.ink)
                        .lineLimit(1)
                        // A long name shrinks a little before it would ever be cut short.
                        .minimumScaleFactor(0.8)
                        .truncationMode(.tail)
                }
                Image(systemName: "chevron.down")
                    .font(.caption2.weight(.bold))
                    .foregroundStyle(LumenPalette.muted)
            }
            .padding(.leading, model == nil ? 12 : 7)
            .padding(.trailing, 12)
            .frame(minHeight: 36)
            .background(LumenPalette.control, in: Capsule())
            .overlay(Capsule().strokeBorder(LumenPalette.controlStroke, lineWidth: 0.5))
            .frame(minHeight: 44)
            .contentShape(Capsule())
        }
        .buttonStyle(.plain)
        // First claim on the row's room (the round buttons keep their size): the space beside it only takes
        // what the name doesn't need, so the name isn't cut short to leave a gap.
        .layoutPriority(1)
        .accessibilityShowsLargeContentViewer { Label(title, systemImage: autoModel ? "sparkles" : "cpu") }
        .accessibilityLabel("Model: " + (autoModel ? "Auto" : layout.map { $0.name + " layout" } ?? model?.name ?? "Not selected"))
        .accessibilityHint("Choose Auto, a layout or a model")
        .accessibilityIdentifier("chooseModel")
    }

    /// While the message is empty, Send's place: a spoken conversation in this chat.
    private var talkButton: some View {
        let ready = composerAligned && hasModel && engine.currentConversation.historyLoaded != false
        return Button {
            dictation.stop()
            deepResearch = false
            talking = true
        } label: {
            Image(systemName: "waveform")
                .font(.callout.weight(.semibold))
                .foregroundStyle(ready ? LumenPalette.accentOnFill : LumenPalette.muted)
                .frame(width: buttonSize, height: buttonSize)
                .background(ready ? LumenPalette.accent : LumenPalette.elevated, in: Circle())
                .frame(minWidth: 44, minHeight: 44)
        }
        .buttonStyle(.plain)
        .disabled(!ready)
        .accessibilityLabel("Talk")
        .accessibilityHint(ready ? "Have a spoken conversation" : "Choose a connected model first.")
        .accessibilityIdentifier("talk")
    }

    /// Tap to talk instead of typing; tap again to stop. The words appear in the message as you speak.
    private var microphone: some View {
        let listening = dictation.isActive
        return Button {
            if listening { dictation.stop() } else { startDictation() }
        } label: {
            Image(systemName: listening ? "waveform" : "mic")
                .font(.body.weight(listening ? .semibold : .regular))
                .foregroundStyle(listening ? LumenPalette.canvas : LumenPalette.muted)
                .symbolEffect(.variableColor.iterative, options: .repeating, isActive: listening && !reduceMotion)
                .frame(width: buttonSize, height: buttonSize)
                .background(listening ? LumenPalette.ink : LumenPalette.control, in: Circle())
                .overlay(Circle().strokeBorder(listening ? .clear : LumenPalette.controlStroke, lineWidth: 0.5))
                .frame(minWidth: 44, minHeight: 44)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .disabled(!composerAligned)
        .accessibilityLabel(listening ? "Stop dictation" : "Dictate")
        .accessibilityHint(listening ? "Keeps what you said in the message" : "Say your message instead of typing it")
        .accessibilityIdentifier("dictate")
    }

    private func startDictation() {
        guard composerAligned else { return }
        let base = composer.draft, account = composer.accountID, chat = composer.conversationID
        let draft = self.composer
        dictation.start { words in
            // Only into the chat it started in: switching chats or accounts stops listening.
            guard draft.accountID == account, draft.conversationID == chat else { return }
            draft.draft = DictationText.merge(draft: base, dictated: words)
        }
    }

    /// Siri, a Shortcut or a link: put its message in the new chat, then send it, listen, or wait for typing.
    private func takeHandoff() {
        guard let next = handoff, composerAligned else { return }
        handoff = nil
        if let text = next.text { composer.draft = DictationText.merge(draft: composer.draft, dictated: text) }
        if next.send {
            // Siri opens Lumen first; the models may still be loading (a cold start, or a refresh on returning).
            // Wait a few seconds for them, in this same chat, then send; otherwise leave the message ready.
            let chat = engine.currentConversation.id, text = composer.draft
            Task { @MainActor in
                for _ in 0..<50 where !canSend { try? await Task.sleep(for: .milliseconds(100)) }
                guard engine.currentConversation.id == chat, composer.draft == text else { return }
                if canSend { send() } else { focused.wrappedValue = true }
            }
        }
        else if next.dictate { startDictation() }
        else { focused.wrappedValue = true }
    }

    /// While you type, open the connections the reply will likely use: Auto's first choice and first backup, or
    /// the model you chose. The reply then starts without that setup.
    private func warmConnections() {
        if let layout {
            engine.warm(Array(layout.reachable(in: connectedModels, health: engine.health?.snapshot() ?? .empty).prefix(2)))
        } else if autoModel {
            let draft = composer.draft.isEmpty ? "hi" : composer.draft
            guard let plan = AutoRouter.plan(text: draft, hasImage: false, conversationCharacters: 0, models: connectedModels,
                                             health: engine.health?.snapshot() ?? .empty) else { return }
            engine.warm([plan.model] + plan.fallbacks.prefix(1))
        } else if let model = engine.selectedModel {
            engine.warm([model])
        }
    }

    private func send() {
        dictation.stop()
        notifier.askOnce()
        guard composerAligned, composer.save() else { return }
        if let layout {
            // A layout: its models in its order, each one the next one's fallback.
            let hasImage = composer.attachmentIDs.contains { (try? engine.attachment(id: $0))?.kind == .image }
            let attempts = layout.reachable(in: connectedModels, needsImages: hasImage, health: engine.health?.snapshot() ?? .empty)
                .compactMap { model in connections.key(for: model).map { ReplyAttempt(model: model, apiKey: $0) } }
            guard let first = attempts.first else {
                engine.errorMessage = hasImage ? "None of the models in \(layout.name) can read photos. Add one that can, or choose another."
                                               : "None of the models in \(layout.name) are connected now."
                return
            }
            Diagnostics.log(.reply, "layout_plan", ["models": attempts.map(\.model.key), "wait": layout.moveOnAfter,
                                                    "moveOnFailure": layout.moveOnFailure, "image": hasImage])
            engine.selectModel(first.model)
            guard engine.submit(prompt: composer.draft, attachmentIDs: composer.attachmentIDs, apiKey: first.apiKey,
                                fallbacks: Array(attempts.dropFirst()), route: layout.name, order: layout.order, research: deepResearch) != nil else { return }
        } else if autoModel {
            // Auto: the best connected model for this message, with the next ones as fallbacks, as on the web.
            let hasImage = composer.attachmentIDs.contains { (try? engine.attachment(id: $0))?.kind == .image }
            // Attached files count too: a long document needs a model that can read it whole.
            let files = composer.attachmentIDs.compactMap { try? engine.attachment(id: $0) } + engine.currentConversation.messages.flatMap { $0.attachments ?? [] }
            let size = engine.currentConversation.messages.reduce(0) { $0 + $1.content.count } + files.reduce(0) { $0 + ($1.text?.count ?? 0) }
            let previous = engine.currentConversation.messages.last { $0.role == .assistant }?.modelID
            let recent = engine.currentConversation.messages.last { $0.role == .user }?.content
            let planning = ContinuousClock.now
            guard let plan = AutoRouter.plan(text: composer.draft, hasImage: hasImage, conversationCharacters: size,
                                             models: connectedModels, previousModelID: previous, recentText: recent,
                                             health: engine.health?.snapshot() ?? .empty, webSearch: !connections.searchKey.isEmpty),
                  let key = connections.key(for: plan.model) else {
                Diagnostics.log(.reply, "auto_no_model", ["image": hasImage, "candidates": connectedModels.count], level: .warning)
                engine.errorMessage = hasImage ? "None of your connected models can read photos. Connect one that can, or choose a model."
                                               : "Connect a provider in Settings › Providers first."
                return
            }
            // Why Auto chose this model (never the message itself: only its length and kind).
            Diagnostics.log(.reply, "auto_plan", ["model": plan.model.key, "reason": plan.reason, "pace": "\(plan.pace)",
                                                  "backups": plan.fallbacks.map(\.key), "candidates": connectedModels.count,
                                                  "chars": composer.draft.count, "image": hasImage, "planMs": ContinuousClock.now - planning])
            engine.selectModel(plan.model)
            let fallbacks = plan.fallbacks.compactMap { model in connections.key(for: model).map { ReplyAttempt(model: model, apiKey: $0) } }
            guard engine.submit(prompt: composer.draft, attachmentIDs: composer.attachmentIDs, apiKey: key,
                                fallbacks: fallbacks, route: plan.reason, pace: plan.pace, research: deepResearch) != nil else { return }
        } else {
            guard let key = connections.key(for: engine.selectedModel),
                  engine.submit(prompt: composer.draft, attachmentIDs: composer.attachmentIDs, apiKey: key, research: deepResearch) != nil else { return }
        }
        sends += 1
        deepResearch = false
        // As in the AI apps people know: once sent, the keyboard goes away and the reply gets the whole screen.
        focused.wrappedValue = false
        composer.discardDraft()
    }
}

/// The composer's surface: solid, with a hairline edge, a faint light along the top and a soft shadow, so it sits
/// above the conversation without the glass's blur of whatever scrolls beneath.
private struct ComposerSurface: View {
    @Environment(\.colorScheme) private var scheme
    var body: some View {
        let shape = RoundedRectangle(cornerRadius: 30, style: .continuous)
        shape
            .fill(LinearGradient(colors: [LumenPalette.composerTop, LumenPalette.composerBottom], startPoint: .top, endPoint: .bottom))
            .overlay(shape.strokeBorder(LumenPalette.composerStroke, lineWidth: 1))
            .overlay(
                shape.inset(by: 1).strokeBorder(
                    LinearGradient(colors: [LumenPalette.composerHighlight, .clear], startPoint: .top, endPoint: .center), lineWidth: 1)
            )
            .shadow(color: .black.opacity(scheme == .dark ? 0.35 : 0.08), radius: 18, y: 8)
    }
}
