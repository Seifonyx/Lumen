import Testing
@testable import LumenCore

struct ModelNamesTests {
    @Test func chipNamesDropCatalogueDetails() {
        #expect(ModelNames.short("Gemma 4 31B IT") == "Gemma 4 31B")
        #expect(ModelNames.short("Llama 4 Scout 17B 16E Instruct") == "Llama 4 Scout 17B 16E")
        #expect(ModelNames.short("meta-llama/llama-4-scout-17b-16e-instruct") == "llama-4-scout-17b-16e")
        #expect(ModelNames.short("Claude Sonnet 4.5 (latest)") == "Claude Sonnet 4.5")
        #expect(ModelNames.short("gemini-2.5-flash-preview-05-20") == "gemini-2.5-flash")
        #expect(ModelNames.short("gpt-4o-2024-08-06") == "gpt-4o")
        #expect(ModelNames.short("Claude Opus 4 20250514") == "Claude Opus 4")
    }

    @Test func chipNamesKeepWhatNamesTheModel() {
        #expect(ModelNames.short("Gemini 3.8 Flash") == "Gemini 3.8 Flash")
        #expect(ModelNames.short("Fixture Model") == "Fixture Model")
        #expect(ModelNames.short("Mistral Large 2") == "Mistral Large 2")
        #expect(ModelNames.short("Instruct") == "Instruct")
        #expect(ModelNames.short("Llama 3.1 405B") == "Llama 3.1 405B")
    }
}
