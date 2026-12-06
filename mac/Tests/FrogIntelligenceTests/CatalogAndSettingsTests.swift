import Foundation
import Testing
@testable import FrogIntelligence

struct CatalogAndSettingsTests {
    @Test func catalogHasUniqueIDsAndExpectedRecommendations() {
        let ids = LocalModel.catalog.map(\.id)
        #expect(Set(ids).count == ids.count)

        let speech = LocalModel.find(LocalModel.recommendedSpeechID)
        #expect(speech?.kind == .speech)
        #expect(speech?.runtime == .parakeet)
        #expect(speech?.isRecommended == true)
        #expect(speech?.parakeetComponents.contains("JointDecisionv3") == true)

        let language = LocalModel.find(LocalModel.recommendedLanguageID)
        #expect(language?.kind == .language)
        #expect(language?.runtime == .mlx)
        #expect(language?.isRecommended == true)

        let v2 = LocalModel.find("parakeet-v2")
        #expect(v2?.englishOnly == true)
        #expect(v2?.parakeetComponents.contains("JointDecision") == true)
        #expect(speech?.englishOnly == false)

        for model in LocalModel.catalog {
            #expect(!model.filePatterns.isEmpty)
            #expect(!model.requiredFiles.isEmpty)
            #expect(model.downloadBytes > 0)
            #expect(model.sourceURL.host == "huggingface.co")
        }
    }

    @Test func modelsSettingsDefaultsAndRoundTrip() throws {
        var settings = ModelsSettings()
        #expect(settings.unloadDelay == 120)
        #expect(settings.speechUnloadDelay == nil)
        #expect(settings.effectiveSpeechUnloadDelay == 120)

        let provider = ProviderConfiguration(kind: .anthropic)
        settings.providers = [provider]
        settings.setChoice(.provider(id: provider.id, model: "claude-sonnet-5"), for: .writing)
        settings.setChoice(.local(id: "qwen3.5-2b"), for: .explain)
        settings.dictation = .local(id: "parakeet-ultra")
        settings.unloadDelay = 300
        settings.speechUnloadDelay = ModelsSettings.keepLoaded

        let data = try JSONEncoder().encode(settings)
        let decoded = try JSONDecoder().decode(ModelsSettings.self, from: data)
        #expect(decoded == settings)
        #expect(decoded.choice(for: .writing) == .provider(id: provider.id, model: "claude-sonnet-5"))
        #expect(decoded.choice(for: .explain) == .local(id: "qwen3.5-2b"))
        #expect(decoded.choice(for: .dictation) == nil)
        #expect(decoded.effectiveSpeechUnloadDelay == ModelsSettings.keepLoaded)
        #expect(decoded.provider(provider.id)?.kind == .anthropic)
    }

    @Test func modelsSettingsDecodesLeniently() throws {
        let validID = UUID()
        let json = """
        {
            "writing": "not-a-valid-ref",
            "explain": {"local": {"id": "qwen3.5-2b"}},
            "dictation": 12345,
            "providers": [
                {"id": "\(validID.uuidString)", "kind": "openAI"},
                {"id": "not-a-uuid", "kind": "unknownKind"},
                {"kind": "openAI"}
            ],
            "unloadDelay": 999999,
            "speechUnloadDelay": -50,
            "futureField": {"nested": true}
        }
        """
        let decoded = try JSONDecoder().decode(ModelsSettings.self, from: Data(json.utf8))
        #expect(decoded.writing == nil)
        #expect(decoded.explain == .local(id: "qwen3.5-2b"))
        #expect(decoded.dictation == nil)
        #expect(decoded.providers.count == 1)
        #expect(decoded.providers[0].id == validID)
        #expect(decoded.providers[0].name == "OpenAI")
        #expect(decoded.providers[0].endpoint == ProviderKind.openAI.defaultEndpoint)
        #expect(!decoded.providers[0].models.isEmpty)
        #expect(decoded.unloadDelay == 28_800)
        #expect(decoded.speechUnloadDelay == ModelsSettings.keepLoaded)
    }

    @Test func modelsSettingsHandlesEmptyObjectAndDelayTitles() throws {
        let decoded = try JSONDecoder().decode(ModelsSettings.self, from: Data("{}".utf8))
        #expect(decoded == ModelsSettings())

        #expect(ModelsSettings.delayTitle(ModelsSettings.keepLoaded) == "Keep loaded")
        #expect(ModelsSettings.delayTitle(0) == "Unload at once")
        #expect(ModelsSettings.delayTitle(30) == "After 30 s")
        #expect(ModelsSettings.delayTitle(120) == "After 2 min")
        #expect(ModelsSettings.delayTitle(3600) == "After 1 hour")
        #expect(ModelsSettings.delayTitle(7200) == "After 2 hours")
    }

    @Test func providerKindAndModelCapabilities() throws {
        #expect(ProviderKind.openAI.isCloud && ProviderKind.openAI.requiresKey && ProviderKind.openAI.supportsTranscription)
        #expect(ProviderKind.anthropic.isCloud && !ProviderKind.anthropic.supportsTranscription)
        #expect(ProviderKind.gemini.isCloud && ProviderKind.gemini.supportsTranscription)
        #expect(ProviderKind.openRouter.isCloud && ProviderKind.openRouter.discoversModels)
        #expect(ProviderKind.ollama.isLocalServer && !ProviderKind.ollama.requiresKey && ProviderKind.ollama.discoversModels)
        #expect(ProviderKind.lmStudio.isLocalServer && ProviderKind.lmStudio.isOpenAIStyle)

        let gemini = ProviderConfiguration(kind: .gemini)
        #expect(gemini.speechModels == gemini.textModels)
        let anthropic = ProviderConfiguration(kind: .anthropic)
        #expect(anthropic.speechModels.isEmpty)

        // ProviderModel defaults missing name & category
        let model = try JSONDecoder().decode(ProviderModel.self, from: Data(#"{"id":"custom-1"}"#.utf8))
        #expect(model.name == "custom-1")
        #expect(model.category == .text)
    }
}
