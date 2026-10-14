import AVFAudio
import FoundationModels
import Foundation
import Observation
import Speech

@MainActor
@Observable
final class DeviceCapabilityService {
    enum PerformanceTier: String { case constrained, standard, high }
    enum SpeechAssetStatus: String, Codable {
        case unavailable
        case unsupportedLocale
        case installed
        case downloading
        case availableForDownload

        var userMessage: String {
            switch self {
            case .unavailable: "A transcrição Apple não está disponível neste aparelho."
            case .unsupportedLocale: "O idioma escolhido não é compatível com a transcrição Apple local."
            case .installed: "Recursos locais do idioma instalados."
            case .downloading: "Os recursos locais do idioma estão sendo baixados."
            case .availableForDownload: "Os recursos locais do idioma estão disponíveis para baixar."
            }
        }
    }

    enum IntelligenceStatus: Equatable {
        case unavailable(String)
        case unsupportedLocale
        case available

        var userMessage: String {
            switch self {
            case .unavailable(let reason): "Inteligência local indisponível: \(reason)"
            case .unsupportedLocale: "O modelo Apple local não oferece suporte ao idioma escolhido."
            case .available: "Modelo Apple local pronto neste iPhone."
            }
        }
    }

    private(set) var supportsRecording = true
    private(set) var supportsSpeechTranscriber = false
    private(set) var supportedSpeechLocales: [Locale] = []
    private(set) var installedSpeechLocales: [Locale] = []
    private(set) var resolvedSpeechLocaleIdentifier: String?
    private(set) var speechAssetStatus: SpeechAssetStatus = .unavailable
    private(set) var speechAssetDownloadProgress: Double?
    private(set) var speechAssetPreparationError: String?
    private(set) var supportsAppleIntelligence = false
    private(set) var intelligenceStatus: IntelligenceStatus = .unavailable("não verificado")
    private(set) var foundationModelContextSize: Int?
    private(set) var iCloudAvailable = false
    private(set) var backgroundProcessingAvailable = true

    var deviceClass: String {
        #if os(iOS)
        "iPhone"
        #elseif os(macOS)
        "Mac"
        #else
        "Apple device"
        #endif
    }

    var performanceTier: PerformanceTier {
        ProcessInfo.processInfo.processorCount >= 8 ? .high : .standard
    }

    func refresh(preferredLocale: Locale? = nil) async {
        supportsRecording = AVAudioSession.sharedInstance().isInputAvailable
        supportsSpeechTranscriber = SpeechTranscriber.isAvailable
        supportedSpeechLocales = await SpeechTranscriber.supportedLocales
        installedSpeechLocales = await SpeechTranscriber.installedLocales
        backgroundProcessingAvailable = true
        refreshIntelligenceCapability(preferredLocale: preferredLocale)

        guard supportsSpeechTranscriber else {
            resolvedSpeechLocaleIdentifier = nil
            speechAssetStatus = .unavailable
            persistSpeechDiagnostics()
            return
        }
        let automaticLocale = await SpeechLocalePolicy.automaticLocale()
        let requested = preferredLocale ?? automaticLocale
        guard let locale = await SpeechTranscriber.supportedLocale(equivalentTo: requested) else {
            resolvedSpeechLocaleIdentifier = requested.identifier
            speechAssetStatus = .unsupportedLocale
            persistSpeechDiagnostics()
            return
        }
        let transcriber = SpeechTranscriber(locale: locale, preset: .timeIndexedTranscriptionWithAlternatives)
        resolvedSpeechLocaleIdentifier = locale.identifier(.bcp47)
        switch await AssetInventory.status(forModules: [transcriber]) {
        case .installed:
            speechAssetStatus = .installed
            speechAssetPreparationError = nil
        case .downloading: speechAssetStatus = .downloading
        case .supported: speechAssetStatus = .availableForDownload
        case .unsupported: speechAssetStatus = .unsupportedLocale
        @unknown default: speechAssetStatus = .unavailable
        }
        persistSpeechDiagnostics()
    }

    /// Os assets de fala pertencem ao sistema, não ao bundle do Prometheus.
    /// Esta operação é idempotente: se o idioma já estiver pronto, ela apenas
    /// atualiza o estado. Quando há download pendente, acompanha o `Progress`
    /// fornecido pelo Speech para que a interface não sugira que a transcrição
    /// está parada.
    func prepareSpeechAssets(preferredLocale: Locale? = nil) async {
        await refresh(preferredLocale: preferredLocale)
        guard supportsSpeechTranscriber,
              speechAssetStatus == .availableForDownload,
              let identifier = resolvedSpeechLocaleIdentifier,
              let locale = await SpeechTranscriber.supportedLocale(
                equivalentTo: Locale(identifier: identifier)
              ) else {
            return
        }

        speechAssetPreparationError = nil
        speechAssetStatus = .downloading
        speechAssetDownloadProgress = 0
        let transcriber = SpeechTranscriber(
            locale: locale,
            preset: .timeIndexedTranscriptionWithAlternatives
        )

        do {
            _ = try await AssetInventory.reserve(locale: locale)
            guard let request = try await AssetInventory.assetInstallationRequest(
                supporting: [transcriber]
            ) else {
                speechAssetDownloadProgress = nil
                await refresh(preferredLocale: locale)
                return
            }

            let progress = request.progress
            let monitor = Task { @MainActor [weak self] in
                while !Task.isCancelled {
                    guard progress.totalUnitCount > 0 else {
                        self?.speechAssetDownloadProgress = nil
                        try? await Task.sleep(for: .milliseconds(250))
                        continue
                    }
                    self?.speechAssetDownloadProgress = min(
                        1,
                        max(0, progress.fractionCompleted)
                    )
                    try? await Task.sleep(for: .milliseconds(250))
                }
            }
            defer { monitor.cancel() }

            try await request.downloadAndInstall()
            speechAssetDownloadProgress = nil
            await refresh(preferredLocale: locale)
        } catch {
            speechAssetDownloadProgress = nil
            speechAssetStatus = .availableForDownload
            speechAssetPreparationError = error.localizedDescription
            persistSpeechDiagnostics()
        }
    }

    private func refreshIntelligenceCapability(preferredLocale: Locale?) {
        let model = SystemLanguageModel.default
        foundationModelContextSize = model.contextSize
        guard model.isAvailable else {
            supportsAppleIntelligence = false
            intelligenceStatus = .unavailable(unavailabilityMessage(for: model))
            return
        }
        guard model.supportsLocale(preferredLocale ?? Locale.current) else {
            supportsAppleIntelligence = false
            intelligenceStatus = .unsupportedLocale
            return
        }
        supportsAppleIntelligence = true
        intelligenceStatus = .available
    }

    private func unavailabilityMessage(for model: SystemLanguageModel) -> String {
        switch model.availability {
        case .available: "o modelo não respondeu como disponível"
        case .unavailable(let reason):
            switch reason {
            case .deviceNotEligible: "este iPhone não é compatível"
            case .appleIntelligenceNotEnabled: "ative Apple Intelligence nos Ajustes"
            case .modelNotReady: "o modelo ainda está sendo preparado"
            @unknown default: "motivo não identificado"
            }
        }
    }

    private func persistSpeechDiagnostics() {
        struct Diagnostics: Codable {
            let checkedAt: Date
            let speechTranscriberAvailable: Bool
            let requestedLocale: String?
            let installedLocales: [String]
            let assetStatus: SpeechAssetStatus
        }
        guard let root = try? FileManager.default.url(
            for: .applicationSupportDirectory,
            in: .userDomainMask,
            appropriateFor: nil,
            create: true
        ) else { return }
        let directory = root.appendingPathComponent("TranscriptionDiagnostics", isDirectory: true)
        try? FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
        let diagnostics = Diagnostics(
            checkedAt: .now,
            speechTranscriberAvailable: supportsSpeechTranscriber,
            requestedLocale: resolvedSpeechLocaleIdentifier,
            installedLocales: installedSpeechLocales.map { $0.identifier(.bcp47) }.sorted(),
            assetStatus: speechAssetStatus
        )
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? encoder.encode(diagnostics).write(
            to: directory.appendingPathComponent("speech-assets.json"),
            options: .atomic
        )
    }
}
