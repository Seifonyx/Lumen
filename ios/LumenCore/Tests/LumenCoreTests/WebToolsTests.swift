import Foundation
import Testing
@testable import LumenCore

struct WebToolsTests {
    private let now = ISO8601DateFormatter().date(from: "2026-12-19T10:00:00Z")!

    @Test func freshFactsSearchAndEverydayQuestionsDont() {
        for text in ["What's the latest news on the Mars mission?", "bitcoin price of today", "Who won the match yesterday?",
                     "weather in Cairo this weekend", "best phones of 2026", "ابحث عن أسعار الذهب اليوم"] {
            #expect(WebIntent.needsSearch(text, now: now), "\(text)")
        }
        for text in ["Write a poem about rain", "Explain recursion simply", "Fix this Swift function", "hi", "What is a prime number?"] {
            #expect(!WebIntent.needsSearch(text, now: now), "\(text)")
        }
    }

    @Test func findsPublicLinksOnly() {
        let links = WebIntent.links(in: "Read https://example.com/a?b=1#top, then (https://news.site.org/x). Not http://192.168.1.4/admin or http://localhost:3000.")
        #expect(links.map(\.absoluteString) == ["https://example.com/a?b=1", "https://news.site.org/x"])
        #expect(WebIntent.links(in: "See https://en.wikipedia.org/wiki/Swift_(programming_language).").first?.absoluteString
                == "https://en.wikipedia.org/wiki/Swift_(programming_language)")
    }

    @Test func recognisesOneYouTubeVideo() {
        let watch = "https://www.youtube.com/watch?v=dQw4w9WgXcQ"
        for link in ["https://youtu.be/dQw4w9WgXcQ", "https://m.youtube.com/watch?v=dQw4w9WgXcQ&t=30", "https://www.youtube.com/shorts/dQw4w9WgXcQ"] {
            #expect(WebIntent.youtube(URL(string: link)!)?.absoluteString == watch)
        }
        #expect(WebIntent.youtube(URL(string: "https://www.youtube.com/@channel")!) == nil)
    }

    @Test func citationsGoAfterTheTextTheyBack() {
        let text = "Cairo is the capital of Egypt. It has about 22 million people."
        let marked = Citations.mark(text, with: [WebCitation(text: "Cairo is the capital of Egypt.", sources: [0]),
                                                 WebCitation(text: "It has about 22 million people.", sources: [1, 0]),
                                                 WebCitation(text: "Text that isn't in the answer.", sources: [2])], sourceCount: 2)
        #expect(marked == "Cairo is the capital of Egypt.[1] It has about 22 million people.[1][2]")
    }

    @Test func readsGeminiGrounding() throws {
        let grounding: [String: Any] = [
            "groundingChunks": [["web": ["uri": "https://vertexaisearch.cloud.google.com/a", "title": "who.int"]],
                                ["web": ["uri": "https://vertexaisearch.cloud.google.com/b", "title": "nature.com"]]],
            "groundingSupports": [["segment": ["text": "A claim."], "groundingChunkIndices": [1]]],
        ]
        let found = try #require(ProviderStreamHandler.sources(grounding))
        #expect(found.0.map(\.title) == ["who.int", "nature.com"])
        #expect(found.1 == [WebCitation(text: "A claim.", sources: [1])])
    }

    @Test func geminiGetsSearchAndTheVideoOnlyWhenAsked() throws {
        let model = AIModel(id: "gemini-2.5-flash", name: "Gemini", providerId: "gemini")
        let messages = [ChatMessage(role: .user, content: "Earlier"), ChatMessage(role: .assistant, content: "Ok"),
                        ChatMessage(role: .user, content: "Summarise it")]
        let plain = try ProviderInput.body(messages: messages, model: model)
        #expect(plain["tools"] == nil)
        let video = URL(string: "https://www.youtube.com/watch?v=dQw4w9WgXcQ")!
        let body = try ProviderInput.body(messages: messages, model: model, tools: ReplyTools(search: true, video: video))
        #expect((body["tools"] as? [[String: Any]])?.first?["google_search"] != nil)
        let contents = try #require(body["contents"] as? [[String: Any]])
        let lastParts = try #require(contents.last?["parts"] as? [[String: Any]])
        #expect((lastParts.first?["fileData"] as? [String: Any])?["fileUri"] as? String == video.absoluteString)
        #expect((contents.first?["parts"] as? [[String: Any]])?.first?["fileData"] == nil)
        // Gemma can't search: no tool is sent.
        let gemma = try ProviderInput.body(messages: messages, model: AIModel(id: "gemma-3-27b-it", name: "Gemma", providerId: "gemini"),
                                           tools: ReplyTools(search: true))
        #expect(gemma["tools"] == nil)
    }

    @Test func sourcesSyncWithTheWebApp() throws {
        let fields: [String: Any] = ["role": "assistant", "text": "Here.[1]", "createdAt": 1.0, "status": "done",
                                     "sources": [["title": "BBC", "url": "https://bbc.co.uk/news"], ["title": "bad", "url": "javascript:x"]]]
        let decoded = try WebChatCodec.message(id: "m1", fields: fields)
        #expect(decoded.sources == [WebSource(title: "BBC", url: "https://bbc.co.uk/news")])
    }
}
