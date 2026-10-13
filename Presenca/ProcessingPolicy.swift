import Foundation

enum ProcessingDeferralReason: String, Codable, Equatable, Sendable {
    case manualSchedule
    case lowBattery
    case lowPowerMode
    case thermalState
    case externalPowerRequired
    case wifiAndExternalPowerRequired

    var userMessage: String {
        switch self {
        case .manualSchedule: "Aguardando você iniciar o processamento"
        case .lowBattery: "Aguardando mais de 20% de bateria"
        case .lowPowerMode: "Aguardando o Modo Pouca Energia ser desativado"
        case .thermalState: "Aguardando o iPhone resfriar"
        case .externalPowerRequired: "Aguardando o iPhone estar carregando"
        case .wifiAndExternalPowerRequired: "Aguardando Wi‑Fi e carregamento"
        }
    }
}

enum ProcessingThermalState: Equatable, Sendable {
    case nominal
    case fair
    case serious
    case critical
}

struct ProcessingResourceSnapshot: Equatable, Sendable {
    let batteryLevel: Float
    let isOnExternalPower: Bool
    let isOnWiFi: Bool
    let lowPowerModeEnabled: Bool
    let thermalState: ProcessingThermalState

    init(
        batteryLevel: Float,
        isOnExternalPower: Bool,
        isOnWiFi: Bool,
        lowPowerModeEnabled: Bool,
        thermalState: ProcessingThermalState
    ) {
        self.batteryLevel = batteryLevel
        self.isOnExternalPower = isOnExternalPower
        self.isOnWiFi = isOnWiFi
        self.lowPowerModeEnabled = lowPowerModeEnabled
        self.thermalState = thermalState
    }
}

struct ProcessingPolicyConfiguration: Equatable {
    let schedule: ProcessingSchedule
    let deferBelowTwentyPercent: Bool
}

enum ProcessingReadiness: Equatable, Sendable {
    case ready
    case deferred(ProcessingDeferralReason)
}

/// Política pura: ela decide somente se a IA local pode começar. A captura de
/// áudio jamais consulta esta regra, portanto bateria e calor não interrompem
/// uma gravação já em andamento.
enum ProcessingPolicyEngine {
    static func automaticReadiness(
        configuration: ProcessingPolicyConfiguration,
        resources: ProcessingResourceSnapshot
    ) -> ProcessingReadiness {
        if let safetyReason = safetyDeferral(resources: resources) {
            return .deferred(safetyReason)
        }

        switch configuration.schedule {
        case .manual:
            return .deferred(.manualSchedule)
        case .whenCharging:
            return resources.isOnExternalPower ? .ready : .deferred(.externalPowerRequired)
        case .wifiAndCharging:
            return resources.isOnExternalPower && resources.isOnWiFi
                ? .ready
                : .deferred(.wifiAndExternalPowerRequired)
        case .automatic:
            if configuration.deferBelowTwentyPercent,
               resources.batteryLevel >= 0,
               resources.batteryLevel < 0.2,
               !resources.isOnExternalPower {
                return .deferred(.lowBattery)
            }
            return .ready
        }
    }

    /// Uma ação explícita do usuário ignora agenda e nível de bateria, mas
    /// ainda respeita o Modo Pouca Energia e calor sério/crítico do sistema.
    static func manualReadiness(resources: ProcessingResourceSnapshot) -> ProcessingReadiness {
        safetyDeferral(resources: resources).map(ProcessingReadiness.deferred) ?? .ready
    }

    private static func safetyDeferral(resources: ProcessingResourceSnapshot) -> ProcessingDeferralReason? {
        if resources.lowPowerModeEnabled { return .lowPowerMode }
        if resources.thermalState == .serious || resources.thermalState == .critical {
            return .thermalState
        }
        return nil
    }
}
