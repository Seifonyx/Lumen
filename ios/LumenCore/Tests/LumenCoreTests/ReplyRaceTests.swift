import Foundation
import Testing
@testable import LumenCore

/// A provider stand-in whose every model has a script: how long before it says anything, whether it fails
/// (when opening, or inside the stream as real providers do), what it says, and whether it hangs.
private final class ScriptedClient: AIStreamingClient, @unchecked Sendable {
    struct Script {
        var delay: Duration = .zero
        var failure: Error?
        var failsOnOpen = false
        var chunks: [ReplyChunk] = [.text("ok")]
        var hangsAfterChunks = false
        var silent = false
    }
    private let lock = NSLock()
    private var scripts: [String: Script]
    private var log: [String] = []
    private var cancelledModels: [String] = []
    init(_ scripts: [String: Script]) { self.scripts = scripts }
    var started: [String] { lock.withLock { log } }
    var cancelled: [String] { lock.withLock { cancelledModels } }

    func stream(messages: [ChatMessage], model: AIModel, apiKey: String) async throws -> AsyncThrowingStream<String, Error> {
        fatalError("Replies use streamChunks")
    }

    func streamChunks(messages: [ChatMessage], model: AIModel, apiKey: String) async throws -> AsyncThrowingStream<ReplyChunk, Error> {
        let script = lock.withLock { () -> Script in log.append(model.id); return scripts[model.id] ?? Script() }
        if script.failsOnOpen, let failure = script.failure { throw failure }
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await Task.sleep(for: script.delay)
                    if script.silent { try await Task.sleep(for: .seconds(60)) }
                    if let failure = script.failure { continuation.finish(throwing: failure); return }
                    for chunk in script.chunks { continuation.yield(chunk) }
                    if script.hangsAfterChunks { try await Task.sleep(for: .seconds(60)) }
                    continuation.finish()
                } catch { continuation.finish(throwing: error) }
            }
            continuation.onTermination = { @Sendable [weak self] reason in
                if case .cancelled = reason { self?.lock.withLock { self?.cancelledModels.append(model.id) } }
                task.cancel()
            }
        }
    }
}

@Suite(.serialized) @MainActor struct ReplyRaceTests {
    private let groqFast = AIModel(id: "llama-3.3-70b-versatile", name: "Llama 3.3 70B", providerId: "groq")
    private let groqOther = AIModel(id: "qwen-2.5-coder-32b", name: "Qwen 2.5 Coder", providerId: "groq")
    private let flash = AIModel(id: "gemini-2.5-flash", name: "Gemini 2.5 Flash", providerId: "gemini")
    private let gpt = AIModel(id: "gpt-4.1-mini", name: "GPT-4.1 mini", providerId: "openai")
    private let claude = AIModel(id: "claude-sonnet-4-5", name: "Claude Sonnet 4.5", providerId: "anthropic")

    private func engine(_ client: ScriptedClient, health: ModelHealth = ModelHealth(), tune: (inout ReplyTimings) -> Void = { _ in }) -> ChatEngine {
        let engine = ChatEngine(client: client, store: MemoryConversationStore())
        engine.health = health
        var timings = ReplyTimings()
        timings.tick = .milliseconds(10)
        tune(&timings)
        engine.timings = timings
        return engine
    }
    private func send(_ engine: ChatEngine, _ first: AIModel, then backups: [AIModel], pace: ReplyPace = .normal) async {
        engine.selectModel(first)
        await engine.submit(prompt: "hi", apiKey: "k", fallbacks: backups.map { ReplyAttempt(model: $0, apiKey: "k") }, route: "test", pace: pace)?.value
    }
    private var reply: (ChatEngine) -> ChatMessage? { { $0.currentConversation.messages.last } }

    private func sendLayout(_ engine: ChatEngine, _ models: [AIModel], after: Duration, onFailure: Bool) async {
        engine.selectModel(models[0])
        await engine.submit(prompt: "hi", apiKey: "k", fallbacks: models.dropFirst().map { ReplyAttempt(model: $0, apiKey: "k") },
                            route: "Coding", order: ReplyOrder(name: "Coding", moveOnAfter: after, moveOnFailure: onFailure))?.value
    }

    @Test func aLayoutRacesItsNextModelInOrderEvenWhenItIsPaid() async {
        // A layout is the person's own order: a slow first model gets the next one raced against it after the
        // layout's wait, whatever its provider charges, and the reply says which layout moved on and why.
        let client = ScriptedClient([groqFast.id: .init(delay: .seconds(5), chunks: [.text("From Groq")]),
                                     gpt.id: .init(chunks: [.text("From OpenAI")]), flash.id: .init(chunks: [.text("From Gemini")])])
        let engine = engine(client)
        let started = ContinuousClock.now
        await sendLayout(engine, [groqFast, gpt, flash], after: .milliseconds(150), onFailure: true)
        #expect(client.started == [groqFast.id, gpt.id], "The next model in the layout's order, not a free one from elsewhere")
        #expect(reply(engine)?.content == "From OpenAI")
        #expect(reply(engine)?.route == "Coding: the first choice was slow to start")
        #expect(ContinuousClock.now - started < .seconds(3))
    }

    @Test func aLayoutThatStaysOnFailureDoesNotMoveOn() async {
        let client = ScriptedClient([groqFast.id: .init(failure: ProviderRequestError.http(429, "Groq")), gpt.id: .init(chunks: [.text("From OpenAI")])])
        let engine = engine(client)
        await sendLayout(engine, [groqFast, gpt], after: .seconds(5), onFailure: false)
        #expect(client.started == [groqFast.id])
        if case .error = reply(engine)?.status {} else { Issue.record("The failure is the reply's outcome") }
    }

    @Test func aLayoutMovesOnAfterAFailureInItsOrder() async {
        let client = ScriptedClient([groqFast.id: .init(failure: ProviderRequestError.http(429, "Groq")),
                                     claude.id: .init(chunks: [.text("From Anthropic")]), flash.id: .init(chunks: [.text("From Gemini")])])
        let engine = engine(client)
        await sendLayout(engine, [groqFast, claude, flash], after: .seconds(5), onFailure: true)
        #expect(client.started == [groqFast.id, claude.id])
        #expect(reply(engine)?.content == "From Anthropic")
        #expect(reply(engine)?.route == "Coding: the first choice was unavailable")
    }

    @Test func layoutsRoundTripAndKeepOnlyConnectedModelsInOrder() {
        let layout = ModelLayout(name: "Coding", models: [gpt.key, "gone:model", groqFast.key], moveOnAfter: 5)
        #expect(ModelLayouts.decode(ModelLayouts.encode([layout])) == [layout])
        #expect(ModelLayouts.decode("not json").isEmpty)
        #expect(layout.available(in: [groqFast, flash, gpt]) == [gpt, groqFast])
    }

    @Test func aFailureInsideTheStreamFallsBackAtOnce() async {
        // Real providers report limits and outages after the request opens, inside the stream.
        let client = ScriptedClient([groqFast.id: .init(failure: ProviderRequestError.http(429, "Groq")), flash.id: .init(chunks: [.text("From Gemini")])])
        let engine = engine(client)
        let started = ContinuousClock.now
        await send(engine, groqFast, then: [flash])
        #expect(client.started == [groqFast.id, flash.id])
        #expect(reply(engine)?.content == "From Gemini")
        #expect(reply(engine)?.status == .completed)
        #expect(reply(engine)?.modelID == flash.id)
        #expect(reply(engine)?.route == "the first choice was unavailable")
        #expect(ContinuousClock.now - started < .seconds(2), "Moving on must not wait for a timer")
    }

    @Test func aSlowFirstChoiceIsRacedByAFreeBackupAndTheFirstToAnswerWins() async {
        let client = ScriptedClient([gpt.id: .init(delay: .seconds(5), chunks: [.text("From OpenAI")]),
                                     groqFast.id: .init(chunks: [.text("From Groq")])])
        let engine = engine(client) { $0.normalHedge = .milliseconds(150); $0.shortestHedge = .milliseconds(50) }
        let started = ContinuousClock.now
        await send(engine, gpt, then: [groqFast])
        #expect(reply(engine)?.content == "From Groq")
        #expect(reply(engine)?.route == "the first choice was slow to start")
        #expect(client.cancelled.contains(gpt.id), "The slower attempt is cancelled once the other answers")
        #expect(ContinuousClock.now - started < .seconds(3))
    }

    @Test func aPaidBackupIsNeverStartedEarly() async {
        // Racing a backup costs a request; only free providers are raced. A paid one waits for the first to fail.
        let client = ScriptedClient([groqFast.id: .init(delay: .milliseconds(600), chunks: [.text("From Groq")]),
                                     gpt.id: .init(chunks: [.text("From OpenAI")])])
        let engine = engine(client) { $0.normalHedge = .milliseconds(100); $0.shortestHedge = .milliseconds(50) }
        await send(engine, groqFast, then: [gpt])
        #expect(client.started == [groqFast.id])
        #expect(reply(engine)?.content == "From Groq")
    }

    @Test func aModelThatDoesNotStartInTimeIsDroppedForTheNext() async {
        let client = ScriptedClient([claude.id: .init(silent: true), gpt.id: .init(chunks: [.text("From OpenAI")])])
        let health = ModelHealth()
        let engine = engine(client, health: health) { $0.normalFirstWord = .milliseconds(300); $0.shortestFirstWord = .milliseconds(100) }
        await send(engine, claude, then: [gpt])
        #expect(reply(engine)?.content == "From OpenAI")
        #expect(client.cancelled.contains(claude.id))
        #expect(health.snapshot().isCooling(claude), "A model that timed out waits at the back for a while")
    }

    @Test func aRefusedKeyDropsTheWholeProviderAndCoolsIt() async {
        let client = ScriptedClient([groqFast.id: .init(failure: ProviderRequestError.http(401, "Groq"), failsOnOpen: true),
                                     flash.id: .init(chunks: [.text("From Gemini")])])
        let health = ModelHealth()
        let engine = engine(client, health: health)
        await send(engine, groqFast, then: [groqOther, flash])
        #expect(client.started == [groqFast.id, flash.id])
        #expect(health.snapshot().isCooling(groqOther), "Every model of a provider that refused the key goes last")
        #expect(!health.snapshot().isCooling(flash))
    }

    @Test func whenEveryModelFailsTheMessageSaysSo() async {
        let client = ScriptedClient([groqFast.id: .init(failure: ProviderRequestError.http(503, "Groq")),
                                     flash.id: .init(failure: ProviderRequestError.http(429, "Google Gemini"))])
        let engine = engine(client)
        await send(engine, groqFast, then: [flash])
        guard case .error(let message) = reply(engine)?.status else { Issue.record("Expected an error"); return }
        #expect(message.contains("None of the 2 models"))
        #expect(engine.isStreaming == false)
    }

    @Test func aChosenModelWithoutBackupsIsGivenTime() async {
        let client = ScriptedClient([gpt.id: .init(delay: .milliseconds(400), chunks: [.text("Slow but sure")])])
        let engine = engine(client) { $0.normalFirstWord = .milliseconds(100); $0.shortestFirstWord = .milliseconds(50) }
        await send(engine, gpt, then: [])
        #expect(reply(engine)?.content == "Slow but sure")
    }

    @Test func reasoningIsKeptApartAndCountsAsAStart() async {
        let client = ScriptedClient([flash.id: .init(chunks: [.reasoning("Let me think. "), .reasoning("Done."), .text("42")])])
        let health = ModelHealth()
        let engine = engine(client, health: health)
        await send(engine, flash, then: [gpt], pace: .quick)
        #expect(reply(engine)?.content == "42")
        #expect(reply(engine)?.thinking == "Let me think. Done.")
        #expect(health.snapshot().measured(flash) != nil, "The time to the first sign of life is learned")
    }

    @Test func thinkingWithoutAnAnswerStillFallsBack() async {
        let client = ScriptedClient([flash.id: .init(failure: nil, chunks: [.reasoning("Hmm")], hangsAfterChunks: false),
                                     gpt.id: .init(chunks: [.text("Answer")])])
        // Gemini thinks, then the stream breaks before any answer.
        final class Breaking: AIStreamingClient, @unchecked Sendable {
            let inner: ScriptedClient
            init(_ inner: ScriptedClient) { self.inner = inner }
            func stream(messages: [ChatMessage], model: AIModel, apiKey: String) async throws -> AsyncThrowingStream<String, Error> { fatalError() }
            func streamChunks(messages: [ChatMessage], model: AIModel, apiKey: String) async throws -> AsyncThrowingStream<ReplyChunk, Error> {
                guard model.providerId == "gemini" else { return try await inner.streamChunks(messages: messages, model: model, apiKey: apiKey) }
                return AsyncThrowingStream { $0.yield(.reasoning("Hmm")); $0.finish(throwing: ProviderRequestError.http(503, "Google Gemini")) }
            }
        }
        let engine = ChatEngine(client: Breaking(client), store: MemoryConversationStore())
        engine.health = ModelHealth()
        engine.selectModel(flash)
        await engine.submit(prompt: "hi", apiKey: "k", fallbacks: [ReplyAttempt(model: gpt, apiKey: "k")])?.value
        #expect(reply(engine)?.content == "Answer")
        #expect(reply(engine)?.thinking == nil)
    }

    @Test func aReplyWaitsWhileItsServerSaysItIsInLine() async {
        // Four times the limit in the queue, then the answer; a server that goes quiet still fails.
        final class Queue: AIStreamingClient, @unchecked Sendable {
            let goesQuiet: Bool
            init(goesQuiet: Bool) { self.goesQuiet = goesQuiet }
            func stream(messages: [ChatMessage], model: AIModel, apiKey: String) async throws -> AsyncThrowingStream<String, Error> { fatalError() }
            func streamChunks(messages: [ChatMessage], model: AIModel, apiKey: String) async throws -> AsyncThrowingStream<ReplyChunk, Error> {
                AsyncThrowingStream { continuation in
                    let task = Task { [goesQuiet] in
                        do {
                            for ahead in (0..<8).reversed() {
                                continuation.yield(.waiting(QueuePlace(ahead: ahead)))
                                try await Task.sleep(for: .milliseconds(50))
                            }
                            if goesQuiet { try await Task.sleep(for: .seconds(60)) }
                            continuation.yield(.text("My turn"))
                            continuation.yield(.cutOff)
                            continuation.finish()
                        } catch { continuation.finish(throwing: error) }
                    }
                    continuation.onTermination = { @Sendable _ in task.cancel() }
                }
            }
        }
        for quiet in [false, true] {
            let engine = ChatEngine(client: Queue(goesQuiet: quiet), store: MemoryConversationStore())
            engine.health = ModelHealth()
            var timings = ReplyTimings()
            timings.tick = .milliseconds(10); timings.manualFirstWord = .milliseconds(100); timings.stall = .milliseconds(150)
            engine.timings = timings
            engine.selectModel(flash)
            await engine.submit(prompt: "hi", apiKey: "k")?.value
            if quiet {
                if case .error = reply(engine)?.status {} else { Issue.record("a silent queue must fail") }
            } else {
                #expect(reply(engine)?.content == "My turn")
                #expect(reply(engine)?.activity == nil)
                #expect(reply(engine)?.notices?.count == 1)
            }
        }
    }

    @Test func aChosenModelThatOnlyThinksIsAskedOnceMore() async {
        // Gemini sometimes thinks and never answers: the model you chose is asked again, and that answer is kept.
        final class OnceSilent: AIStreamingClient, @unchecked Sendable {
            private let lock = NSLock()
            private var calls = 0
            var count: Int { lock.withLock { calls } }
            func stream(messages: [ChatMessage], model: AIModel, apiKey: String) async throws -> AsyncThrowingStream<String, Error> { fatalError() }
            func streamChunks(messages: [ChatMessage], model: AIModel, apiKey: String) async throws -> AsyncThrowingStream<ReplyChunk, Error> {
                let first = lock.withLock { calls += 1; return calls == 1 }
                return AsyncThrowingStream { continuation in
                    if first { continuation.yield(.reasoning("Hmm")); continuation.finish(throwing: ProviderRequestError.emptyResponse) }
                    else { continuation.yield(.text("Second time")); continuation.finish() }
                }
            }
        }
        let client = OnceSilent()
        let engine = ChatEngine(client: client, store: MemoryConversationStore())
        engine.health = ModelHealth()
        engine.selectModel(flash)
        await engine.submit(prompt: "hi", apiKey: "k")?.value
        #expect(client.count == 2)
        #expect(reply(engine)?.content == "Second time")
        #expect(reply(engine)?.thinking == nil)
    }

    @Test func aReplyThatStopsArrivingEndsWithAnErrorAndKeepsItsText() async {
        let client = ScriptedClient([gpt.id: .init(chunks: [.text("Partial")], hangsAfterChunks: true)])
        let engine = engine(client) { $0.stall = .milliseconds(300) }
        await send(engine, gpt, then: [])
        #expect(reply(engine)?.content == "Partial")
        guard case .error(let message) = reply(engine)?.status else { Issue.record("Expected a stall"); return }
        #expect(message.contains("stopped sending"))
    }

    @Test func stoppingCancelsEveryAttempt() async throws {
        let client = ScriptedClient([gpt.id: .init(silent: true), groqFast.id: .init(silent: true)])
        let engine = engine(client) { $0.normalHedge = .milliseconds(50); $0.shortestHedge = .milliseconds(20) }
        engine.selectModel(gpt)
        let task = engine.submit(prompt: "hi", apiKey: "k", fallbacks: [ReplyAttempt(model: groqFast, apiKey: "k")])
        let deadline = ContinuousClock.now + .seconds(3)
        while client.started.count < 2, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        engine.stopStreaming()
        await task?.value
        while client.cancelled.count < 2, ContinuousClock.now < deadline { try await Task.sleep(for: .milliseconds(10)) }
        #expect(Set(client.cancelled) == [gpt.id, groqFast.id])
        #expect(reply(engine)?.status == .stopped)
    }
}

@Suite struct AutoSpeedAndHealthTests {
    private let llama = AIModel(id: "llama-3.3-70b-versatile", name: "Llama 3.3 70B", providerId: "groq")
    private let mistral = AIModel(id: "mistral-medium-latest", name: "Mistral Medium", providerId: "mistral")
    private let r1 = AIModel(id: "deepseek-r1-distill-llama-70b", name: "DeepSeek R1 Distill", providerId: "groq")
    private let flash = AIModel(id: "gemini-2.5-flash", name: "Gemini 2.5 Flash", providerId: "gemini")

    @Test func theModelMeasuredFastestHereWinsSmallTalk() throws {
        var health = ModelHealthSnapshot()
        health.firstToken[llama.key] = 3.5
        health.firstToken[flash.key] = 0.4
        let plan = try #require(AutoRouter.plan(text: "hey, how are you?", hasImage: false, conversationCharacters: 0, models: [llama, flash], health: health))
        #expect(plan.model == flash)
        #expect(plan.pace == .quick)
        #expect(plan.reason.contains("starts answering"))
        health.firstToken[llama.key] = 0.3
        health.firstToken[flash.key] = 3.5
        #expect(AutoRouter.plan(text: "hey, how are you?", hasImage: false, conversationCharacters: 0, models: [llama, flash], health: health)?.model == llama)
    }

    @Test func modelsThatJustFailedGoLast() throws {
        var health = ModelHealthSnapshot()
        let now = Date()
        health.coolingModels[flash.key] = now.addingTimeInterval(60)
        let plan = try #require(AutoRouter.plan(text: "hi", hasImage: false, conversationCharacters: 0, models: [flash, llama], health: health, now: now))
        #expect(plan.model == llama)
        #expect(plan.fallbacks.last == flash)
        health.coolingProviders["groq"] = now.addingTimeInterval(60)
        let both = try #require(AutoRouter.plan(text: "hi", hasImage: false, conversationCharacters: 0, models: [flash, llama], health: health, now: now))
        #expect(both.reason == "the only choice available right now")
    }

    @Test func unreliableModelsSink() throws {
        var health = ModelHealthSnapshot()
        health.firstToken[llama.key] = 0.4; health.firstToken[flash.key] = 0.4
        health.reliability[llama.key] = 0.2
        #expect(AutoRouter.plan(text: "hello", hasImage: false, conversationCharacters: 0, models: [llama, flash], health: health)?.model == flash)
    }

    @Test func modelsThatAlwaysReasonFirstAreKeptForHardQuestions() throws {
        #expect(AutoRouter.plan(text: "thanks!", hasImage: false, conversationCharacters: 0, models: [r1, llama])?.model == llama)
        let hard = try #require(AutoRouter.plan(text: "Prove that the square root of 2 is irrational, step by step", hasImage: false,
                                                conversationCharacters: 0, models: [r1, mistral]))
        #expect(hard.model == r1)
        #expect(hard.reason == "thinks step by step")
    }

    @Test func aShortFollowUpKeepsTheEarlierTask() throws {
        let plan = try #require(AutoRouter.plan(text: "and in Swift?", hasImage: false, conversationCharacters: 400, models: [llama, flash],
                                                recentText: "Write a Python function that parses dates"))
        #expect(plan.pace == .heavy)
    }

    @Test func aConversationTooLongForAModelSkipsIt() throws {
        let small = AIModel(id: "tiny-8k", name: "Tiny", providerId: "groq", contextWindow: 8_000)
        let plan = try #require(AutoRouter.plan(text: "continue", hasImage: false, conversationCharacters: 90_000, models: [small, flash]))
        #expect(plan.model == flash)
        #expect(!plan.fallbacks.contains(small))
    }

    @Test func askingForTheBestPicksTheStrongest() throws {
        let pro = AIModel(id: "gemini-2.5-pro", name: "Gemini 2.5 Pro", providerId: "gemini")
        let plan = try #require(AutoRouter.plan(text: "Give me a detailed, careful answer: what is a good name for a cat?", hasImage: false,
                                                conversationCharacters: 0, models: [llama, flash, pro]))
        #expect(plan.model == pro)
    }

    @Test func backupsComeFromOtherProvidersFirst() throws {
        let scout = AIModel(id: "meta-llama/llama-4-scout-17b-16e-instruct", name: "Llama 4 Scout", providerId: "groq")
        let plan = try #require(AutoRouter.plan(text: "hello", hasImage: false, conversationCharacters: 0, models: [llama, scout, flash]))
        #expect(plan.fallbacks.first?.providerId != plan.model.providerId)
    }

    @Test @MainActor func healthIsRememberedAcrossLaunches() throws {
        final class Box: ModelHealthStore, @unchecked Sendable {
            var data: Data?
            func load() -> Data? { data }
            func save(_ data: Data) { self.data = data }
        }
        let box = Box()
        let first = ModelHealth(store: box)
        first.noteFirstToken(flash, seconds: 0.8)
        first.noteFirstToken(flash, seconds: 0.4)
        first.noteFailure(llama, .overloaded)
        first.noteFailure(llama, .overloaded)
        let second = ModelHealth(store: box)
        let measured = try #require(second.snapshot().measured(flash))
        #expect(abs(measured - 0.64) < 0.01)
        #expect((second.snapshot().reliability[llama.key] ?? 1) < 0.5)
        #expect(!second.snapshot().isCooling(llama), "Cooldowns last minutes, not across launches")
    }

    @Test func failuresAreClassified() {
        #expect(ReplyFailure.classify(ProviderRequestError.http(401, "x")) == .keyRefused)
        #expect(ReplyFailure.classify(ProviderRequestError.http(402, "x")) == .outOfCredit)
        #expect(ReplyFailure.classify(ProviderRequestError.http(429, "x")) == .rateLimited)
        #expect(ReplyFailure.classify(ProviderRequestError.http(404, "x")) == .retired)
        #expect(ReplyFailure.classify(ProviderRequestError.http(502, "x")) == .overloaded)
        #expect(ReplyFailure.classify(URLError(.notConnectedToInternet)) == .network)
        #expect(ReplyFailure.classify(URLError(.timedOut)) == .timedOut)
        #expect(ReplyFailure.classify(ProviderRequestError.noAnswer("x")) == .timedOut)
        #expect(ReplyFailure.classify(CancellationError()) == .cancelled)
    }
}
