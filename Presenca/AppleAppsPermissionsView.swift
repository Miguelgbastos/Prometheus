#if os(iOS)
import SwiftUI

struct AppleAppsPermissionRow: View {
    @Environment(\.dynamicTypeSize) private var textSize
    let app: ApplePermissionApp
    let state: ApplePermissionState
    let requesting: Bool
    let disabled: Bool
    let activate: () -> Void
    var body: some View {
        Group {
            if textSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 12) {
                    HStack(spacing: 12) { icon; Text(app.title).font(.title3) }
                    description
                    action
                }
            } else {
                HStack(alignment: .center, spacing: 12) {
                    icon
                    VStack(alignment: .leading, spacing: 5) {
                        Text(app.title).font(.title3)
                        description
                    }
                    Spacer(minLength: 4)
                    action
                }
            }
        }
        .padding(.vertical, 10)
        .accessibilityElement(children: .contain)
    }
    private var icon: some View {
        Image(systemName: app.symbol).font(.title2).foregroundStyle(.tint)
            .frame(width: 44, height: 44)
            .background(.quaternary, in: .rect(cornerRadius: 12))
            .accessibilityHidden(true)
    }
    private var description: some View {
        VStack(alignment: .leading, spacing: 5) {
            Text(app.detail).font(.subheadline).foregroundStyle(.secondary)
            if state == .restricted {
                Text("Permissão limitada pelas restrições deste aparelho.").font(.caption).foregroundStyle(.secondary)
            } else if state == .denied || state == .insufficient {
                Text("Acesso não permitido. Revise nos Ajustes.").font(.caption).foregroundStyle(.secondary)
            }
        }
    }
    @ViewBuilder private var action: some View {
        if requesting {
            ProgressView().accessibilityLabel("Solicitando permissão de \(app.title)")
                .frame(minWidth: 44, minHeight: 44)
        } else if state.action == .none {
            Text(state.title).font(.subheadline.weight(.medium)).foregroundStyle(.secondary)
                .padding(.horizontal, 16).padding(.vertical, 12)
                .background(.quaternary, in: .capsule)
                .accessibilityLabel("\(app.title): \(state.title)")
        } else {
            Button(state.title, action: activate)
                .buttonStyle(.borderedProminent).controlSize(.large)
                .disabled(disabled)
                .accessibilityLabel("\(state.title) para \(app.title)")
                .accessibilityIdentifier("appleApps.\(app.rawValue).action")
        }
    }
}

struct AppleAppsPermissionsContent: View {
    @Bindable var controller: AppleAppsPermissionsController
    let activate: (ApplePermissionApp) -> Void
    var body: some View {
        List {
            Section {
                Text("Este iPhone").font(.title3.weight(.semibold))
                Text("Permita o acesso aqui ou quando decidir criar uma tarefa ou um compromisso a partir de uma reunião.")
                    .foregroundStyle(.secondary)
                ForEach(ApplePermissionApp.allCases) { app in
                    AppleAppsPermissionRow(app: app, state: controller.state(for: app), requesting: controller.requesting == app,
                        disabled: controller.requesting != nil) { activate(app) }
                }
            }
            .listRowSeparator(.hidden)
            Section {
                Text("Você continua revisando cada sugestão antes de criar tarefas ou eventos. Permitir acesso não cria nada automaticamente.")
                Text("Calendário: acesso somente para adicionar eventos. Lembretes: o iOS solicita acesso completo, mas o Prometheus não consulta seus lembretes existentes.")
                Text("As permissões valem somente para este aparelho. Você pode alterá-las nos Ajustes do iPhone.")
            }
            .font(.footnote).foregroundStyle(.secondary)
            .listRowSeparator(.hidden)
            if let message = controller.message {
                Section { Text(message).font(.callout).foregroundStyle(.secondary) }
                    .listRowSeparator(.hidden)
            }
        }
        .listStyle(.plain)
        .navigationTitle("Apps Apple")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar { ToolbarItem(placement: .topBarTrailing) {
            Text("\(controller.allowedCount)/2").font(.subheadline).foregroundStyle(.secondary)
                .accessibilityLabel("\(controller.allowedCount) de 2 apps permitidos")
        } }
    }
}

struct AppleAppsPermissionsView: View {
    @Environment(\.scenePhase) private var scenePhase
    @State private var controller = AppleAppsPermissionsController()
    var body: some View {
        AppleAppsPermissionsContent(controller: controller) { app in
            Task { await controller.activate(app) }
        }
        .onAppear { controller.refresh() }
        .onChange(of: scenePhase) { _, phase in if phase == .active { controller.refresh() } }
    }
}
#endif
