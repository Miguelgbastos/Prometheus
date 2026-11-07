import AppKit
import Foundation
import SwiftUI

private struct SettingsNoNetwork: UserSettingsTransport {
    func exchange(_ edits: [UserSettingsEdit]) async throws -> UserSettingsDocument { throw URLError(.notConnectedToInternet) }
}
@main struct UserSettingsLayoutChecks {
    static func main() throws {
        _ = NSApplication.shared.setActivationPolicy(.prohibited)
        let suite = "prometheus-checks-settings-layout-" + UUID().uuidString
        let defaults = UserDefaults(suiteName: suite)!
        defer { defaults.removePersistentDomain(forName: suite) }
        let settings = UserSettingsStore(defaults: defaults, transport: SettingsNoNetwork())
        settings.setTemplate(.executive)
        let output = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("build/functional-delivery-settings")
        try FileManager.default.createDirectory(at: output, withIntermediateDirectories: true)
        for scheme in [ColorScheme.light, .dark] {
            let content = Form { AnalysisPreferencesSection(settings: settings) }
                .formStyle(.grouped).environment(\.colorScheme, scheme)
                .environment(\.locale, Locale(identifier: "pt_BR"))
                .frame(width: 640, height: 330).background(Color(nsColor: .windowBackgroundColor))
            let host = NSHostingView(rootView: content); host.sizingOptions = []
            let window = NSWindow(contentRect: CGRect(x: -20_000, y: -20_000, width: 640, height: 330), styleMask: [.borderless], backing: .buffered, defer: false)
            window.isReleasedWhenClosed = false
            window.appearance = NSAppearance(named: scheme == .dark ? .darkAqua : .aqua)
            window.contentView = host; host.frame = CGRect(x: 0, y: 0, width: 640, height: 330)
            host.layoutSubtreeIfNeeded(); RunLoop.current.run(until: Date().addingTimeInterval(0.15)); host.layoutSubtreeIfNeeded()
            guard let image = host.bitmapImageRepForCachingDisplay(in: host.bounds) else { throw Failure.render }
            host.cacheDisplay(in: host.bounds, to: image)
            guard let bytes = image.representation(using: .png, properties: [:]), bytes.count > 1000 else { throw Failure.render }
            try bytes.write(to: output.appendingPathComponent("settings-\(scheme).png"), options: .atomic)
            precondition(!settings.isSyncing)
            window.close()
        }
        print("PASS: ajustes compartilhados renderizados em claro/escuro no Mac, com preferências sintéticas e sem rede ou janela ativa.")
    }
    enum Failure: Error { case render }
}
