import Foundation
import Testing
@testable import LumenCore

struct ModelLineupTests {
    private func ids(_ list: [String], _ provider: String) -> [String] {
        ModelLineup.current(list.map { AIModel(id: $0, name: $0, providerId: provider) }).map(\.id)
    }

    @Test func dropsSnapshotsAndOldGenerationsOfGemini() {
        let kept = ids(["gemini-3-flash-preview", "gemini-2.5-flash", "gemini-2.5-flash-preview-09-2025", "gemini-2.0-flash",
                        "gemini-2.0-flash-001", "gemini-1.5-flash", "gemini-flash-latest", "gemma-3-27b-it"], "gemini")
        #expect(kept == ["gemini-3-flash-preview", "gemini-2.5-flash", "gemini-flash-latest", "gemma-3-27b-it"])
    }

    @Test func keepsOneEntryPerModelPreferringTheStableName() {
        #expect(ids(["gpt-4o", "gpt-4o-2024-08-06", "gpt-5", "gpt-5-2025-08-07", "gpt-3.5-turbo", "o3", "o1"], "openai")
                == ["gpt-4o", "gpt-5", "o3"])
        // A moving alias outlives its dated releases.
        #expect(ids(["mistral-large-2411", "mistral-large-latest", "mistral-small-2503", "mistral-small-2506"], "mistral")
                == ["mistral-large-latest", "mistral-small-2506"])
    }

    @Test func sizesAreNotVersions() {
        #expect(ids(["gpt-oss-120b", "gpt-oss-20b", "qwen/qwen3-32b", "llama-3.1-8b-instant"], "groq")
                == ["gpt-oss-120b", "gpt-oss-20b", "qwen/qwen3-32b", "llama-3.1-8b-instant"])
    }

    @Test func dropsRetiredFamilies() {
        #expect(ids(["@cf/meta/llama-2-7b-chat-fp16", "@hf/thebloke/zephyr-7b-beta-awq", "@cf/meta/llama-3.1-8b-instruct"], "cloudflare")
                == ["@cf/meta/llama-3.1-8b-instruct"])
        #expect(ids(["claude-sonnet-4-5-20250929", "claude-3-haiku-20240307"], "anthropic") == ["claude-sonnet-4-5-20250929"])
    }

    @Test func freeIsPerModel() {
        #expect(AIModel(id: "gemini-2.5-flash", name: "", providerId: "gemini").isFree)
        #expect(AIModel(id: "gemma-3-27b-it", name: "", providerId: "gemini").isFree)
        #expect(!AIModel(id: "gemini-2.5-pro", name: "", providerId: "gemini").isFree)
        #expect(AIModel(id: "llama-3.3-70b-versatile", name: "", providerId: "groq").isFree)
        #expect(!AIModel(id: "gpt-5", name: "", providerId: "openai").isFree)
    }

    @Test @MainActor func retiredModelsStayHiddenForAWeek() {
        let health = ModelHealth()
        let model = AIModel(id: "gone", name: "Gone", providerId: "groq")
        let now = Date()
        health.noteFailure(model, .retired, at: now)
        #expect(health.snapshot(at: now.addingTimeInterval(3 * 24 * 3600)).unavailable.contains(model.key))
        #expect(!health.snapshot(at: now.addingTimeInterval(8 * 24 * 3600)).unavailable.contains(model.key))
        health.noteFailure(model, .retired, at: now)
        health.noteSuccess(model, at: now)
        #expect(!health.snapshot(at: now).unavailable.contains(model.key))
    }
}

struct ModelLineupChatTests {
    @Test func onlyChatModelsAreListed() {
        let ids = ["meta-llama/llama-prompt-guard-2-22m", "openai/gpt-oss-safeguard-20b", "whisper-large-v3", "llama-3.3-70b-versatile",
                   "nomic-embed-text", "canopylabs/orpheus-v1-english", "qwen/qwen3-32b"]
        let kept = ModelLineup.current(ids.map { AIModel(id: $0, name: $0, providerId: "groq") }).map(\.id)
        #expect(Set(kept) == ["llama-3.3-70b-versatile", "qwen/qwen3-32b"])
    }
}
