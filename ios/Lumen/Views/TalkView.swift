import SwiftUI
import LumenCore

/// A spoken conversation in the open chat: Lumen listens, sends what you said once you pause, reads the reply
/// aloud and listens again. Speech is recognised and spoken on the iPhone; only the words are sent, as when typing.
struct TalkView: View {
    enum Phase: Equatable { case listening, thinking, speaking, paused }

    let engine: ChatEngine
    /// Sends the words as a message; false when it couldn't be sent.
    let send: (String) -> Bool
    @Environment(Dictation.self) private var dictation
    @Environment(ReadAloud.self) private var readAloud
    @Environment(\.dismiss) private var dismiss
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @Environment(\.scenePhase) private var scenePhase
    @State private var phase: Phase = .paused
    @State private var heard = ""
    @State private var lastWords = ContinuousClock.now
    @State private var replyID: String?
    @State private var problem: String?
    @State private var silence: Task<Void, Never>?
    @State private var turns = 0

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                Spacer()
                Button("End", systemImage: "xmark", action: end)
                    .labelStyle(.iconOnly)
                    .font(.body.weight(.semibold))
                    .foregroundStyle(LumenPalette.ink)
                    .frame(width: 44, height: 44)
                    .background(LumenPalette.control, in: Circle())
                    .overlay(Circle().strokeBorder(LumenPalette.controlStroke, lineWidth: 0.5))
                    .buttonStyle(.plain)
                    .accessibilityIdentifier("endTalk")
            }
            .padding(.horizontal, LumenSpacing.screen)
            .padding(.top, 8)

            Spacer(minLength: 20)
            Button(action: tapPresence) { TalkPresence(phase: phase, reduceMotion: reduceMotion) }
                .buttonStyle(.plain)
                .accessibilityLabel(status)
                .accessibilityHint(phase == .speaking ? "Stops the reply and listens" : phase == .paused ? "Starts listening" : "")
                .accessibilityIdentifier("talkPresence")
            Text(status)
                .font(.title3.weight(.semibold))
                .foregroundStyle(LumenPalette.ink)
                .padding(.top, 28)
                .contentTransition(.opacity)
                .accessibilityHidden(true)
            Text(problem ?? heard)
                .font(.body)
                .foregroundStyle(problem == nil ? LumenPalette.muted : .red)
                .multilineTextAlignment(.center)
                .lineLimit(4)
                .frame(minHeight: 66, alignment: .top)
                .padding(.horizontal, 32)
                .padding(.top, 8)
                .accessibilityIdentifier("talkHeard")
            Spacer(minLength: 20)

            Button(phase == .paused ? "Resume" : "Pause", systemImage: phase == .paused ? "mic.fill" : "pause.fill", action: togglePause)
                .labelStyle(.iconOnly)
                .font(.title3.weight(.semibold))
                .foregroundStyle(phase == .paused ? LumenPalette.accentOnFill : LumenPalette.ink)
                .frame(width: 64, height: 64)
                .background(phase == .paused ? LumenPalette.accent : LumenPalette.control, in: Circle())
                .overlay(Circle().strokeBorder(phase == .paused ? .clear : LumenPalette.controlStroke, lineWidth: 0.5))
                .buttonStyle(.plain)
                .accessibilityIdentifier("pauseTalk")
                .padding(.bottom, 28)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(LumenPalette.canvas.ignoresSafeArea())
        .animation(reduceMotion ? nil : .smooth(duration: 0.3), value: phase)
        .sensoryFeedback(.impact(weight: .light), trigger: turns)
        .onAppear(perform: listen)
        .onDisappear(perform: stopAll)
        .onChange(of: engine.isStreaming) { _, streaming in if !streaming, phase == .thinking { replied() } }
        .onChange(of: readAloud.speakingID) { _, id in if id == nil, phase == .speaking { listen() } }
        .onChange(of: dictation.state) { _, state in if state == .idle, phase == .listening { heardAll() } }
        .onChange(of: scenePhase) { _, scene in if scene != .active, phase == .listening || phase == .speaking { pause() } }
    }

    private var status: String {
        switch phase {
        case .listening: heard.isEmpty ? "Listening" : "Listening…"
        case .thinking: "Thinking"
        case .speaking: "Speaking"
        case .paused: "Paused"
        }
    }

    private func listen() {
        readAloud.stop()
        guard !engine.isStreaming else { phase = .thinking; return }
        heard = ""
        problem = nil
        phase = .listening
        lastWords = .now
        dictation.start { words in
            heard = words
            lastWords = .now
        }
        // A pause in speaking ends your turn.
        silence?.cancel()
        silence = Task { @MainActor in
            while !Task.isCancelled, phase == .listening {
                try? await Task.sleep(for: .milliseconds(200))
                if !heard.trimmingCharacters(in: .whitespaces).isEmpty, ContinuousClock.now - lastWords > .milliseconds(1400) {
                    dictation.stop()
                    return
                }
            }
        }
    }

    /// Listening ended: by a pause, by the recogniser, or with an error.
    private func heardAll() {
        silence?.cancel()
        let words = heard.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !words.isEmpty else {
            if let error = dictation.errorMessage, !error.contains("couldn't hear") {
                problem = error
                phase = .paused
            } else {
                listen()
            }
            return
        }
        guard send(words) else {
            problem = engine.errorMessage ?? "That couldn't be sent. Check the model in the chat."
            phase = .paused
            return
        }
        turns += 1
        replyID = engine.currentConversation.messages.last(where: { $0.role == .assistant })?.id
        phase = engine.isStreaming ? .thinking : .paused
        if !engine.isStreaming { replied() }
    }

    private func replied() {
        guard let reply = engine.currentConversation.messages.last(where: { $0.role == .assistant }),
              !reply.content.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else {
            problem = engine.errorMessage ?? "No reply came back."
            phase = .paused
            return
        }
        heard = ""
        phase = .speaking
        readAloud.toggle(id: reply.id, markdown: reply.content)
        if readAloud.speakingID == nil { listen() }
    }

    private func tapPresence() {
        switch phase {
        case .speaking: listen()
        case .paused: listen()
        case .listening: if !heard.isEmpty { dictation.stop() }
        case .thinking: break
        }
    }

    private func togglePause() { phase == .paused ? listen() : pause() }

    private func pause() {
        silence?.cancel()
        phase = .paused
        dictation.stop()
        readAloud.stop()
    }

    private func stopAll() {
        silence?.cancel()
        phase = .paused
        dictation.stop()
        readAloud.stop()
    }

    private func end() {
        stopAll()
        dismiss()
    }
}

/// The shape at the centre of a spoken conversation: rings that breathe while listening, turn while thinking and
/// swell in Lumen's colour while speaking.
private struct TalkPresence: View {
    let phase: TalkView.Phase
    let reduceMotion: Bool

    var body: some View {
        TimelineView(.animation(paused: reduceMotion || phase == .paused)) { context in
            let t = context.date.timeIntervalSinceReferenceDate
            ZStack {
                ForEach(0..<3, id: \.self) { ring in
                    Circle()
                        .strokeBorder(tint.opacity(0.18 + Double(2 - ring) * 0.14), lineWidth: phase == .speaking ? 3 : 1.5)
                        .scaleEffect(scale(ring, t))
                }
                Circle()
                    .fill(tint.opacity(phase == .paused ? 0.12 : 0.9))
                    .frame(width: 96, height: 96)
                    .scaleEffect(phase == .speaking ? 1 + 0.06 * sin(t * 6) : 1)
                if phase == .thinking {
                    Circle()
                        .trim(from: 0, to: 0.22)
                        .stroke(tint, style: StrokeStyle(lineWidth: 3, lineCap: .round))
                        .frame(width: 150, height: 150)
                        .rotationEffect(.radians(reduceMotion ? 0 : t * 3))
                }
                Image(systemName: phase == .paused ? "mic.slash" : phase == .speaking ? "speaker.wave.2.fill" : "waveform")
                    .font(.title.weight(.semibold))
                    .foregroundStyle(phase == .paused ? LumenPalette.muted : phase == .speaking ? LumenPalette.accentOnFill : LumenPalette.canvas)
            }
        }
        .frame(width: 220, height: 220)
        .contentShape(Circle())
    }

    private var tint: Color { phase == .speaking ? LumenPalette.accent : LumenPalette.ink }

    private func scale(_ ring: Int, _ t: TimeInterval) -> CGFloat {
        let base = 0.5 + CGFloat(ring) * 0.17
        guard !reduceMotion, phase != .paused else { return base }
        let speed = phase == .speaking ? 4.0 : 1.6
        return base + 0.04 * CGFloat(sin(t * speed - Double(ring) * 0.8))
    }
}
