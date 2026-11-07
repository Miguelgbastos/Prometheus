import SwiftUI

/// Native settings rows shared by phone, tablet and Mac; no independent design system.
struct AnalysisPreferencesSection: View {
    @State private var settings: UserSettingsStore
    init(settings: UserSettingsStore = .shared) { self.settings = settings }
    var body: some View {
        Section("Formato das próximas análises") {
            Picker("Idioma do resumo", selection: Binding(get: { settings.configuration.outputLanguage }, set: settings.setLanguage)) {
                ForEach(AnalysisOutputLanguage.allCases) { language in Text(language.title).tag(language) }
            }
            Picker("Formato", selection: Binding(get: { settings.configuration.template }, set: settings.setTemplate)) {
                ForEach(AnalysisTemplate.allCases) { template in Text(template.title).tag(template) }
            }
            Text("Aplica-se às novas análises. A transcrição, as citações e os resultados já salvos são preservados. O idioma escolhido precisa estar disponível no modelo local da Apple.")
                .font(.footnote).foregroundStyle(.secondary)
            if let status = settings.status { Text(status).font(.footnote).foregroundStyle(.secondary) }
        }
    }
}
