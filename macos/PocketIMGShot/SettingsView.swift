import AppKit
import Combine
import ServiceManagement
import SwiftUI

@MainActor
struct SettingsView: View {
    let controller: AppController
    @ObservedObject private var settings: AppSettings
    @StateObject private var launchAtLogin = LaunchAtLogin()
    @State private var serverAddress = ""
    @State private var token = ""

    init(controller: AppController) {
        self.controller = controller
        settings = controller.settings
    }

    var body: some View {
        Form {
            Section(L10n.text("settings.general.section", language: settings.language)) {
                Picker(
                    L10n.text("settings.language", language: settings.language),
                    selection: Binding(
                        get: { settings.language },
                        set: controller.setLanguage
                    )
                ) {
                    ForEach(AppLanguage.allCases) { language in
                        Text(language.displayName(in: settings.language)).tag(language)
                    }
                }

                Toggle(
                    L10n.text("settings.launch_at_login", language: settings.language),
                    isOn: Binding(
                        get: { launchAtLogin.status == .enabled },
                        set: launchAtLogin.setEnabled
                    )
                )
                .disabled(launchAtLogin.status == .requiresApproval)
                if launchAtLogin.status == .requiresApproval {
                    HStack {
                        Button(L10n.text("settings.approve_login", language: settings.language)) {
                            SMAppService.openSystemSettingsLoginItems()
                        }
                        Button(L10n.text("settings.remove_login", language: settings.language)) {
                            launchAtLogin.setEnabled(false)
                        }
                    }
                }
                if launchAtLogin.status == .notFound {
                    Text(L10n.text("settings.login_unavailable", language: settings.language))
                        .font(.caption)
                        .foregroundStyle(.secondary)
                } else if launchAtLogin.updateFailed {
                    Text(L10n.text("settings.login_failed", language: settings.language))
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            Section(L10n.text("settings.service.section", language: settings.language)) {
                HStack {
                    HStack(spacing: 5) {
                        Text(L10n.text("settings.server_address", language: settings.language))
                        SettingsHelpButton(
                            text: L10n.text("settings.server_address.help", language: settings.language)
                        )
                    }
                    Spacer()
                    TextField(
                        "",
                        text: $serverAddress,
                        prompt: Text("https://img.example.com")
                    )
                        .labelsHidden()
                        .textFieldStyle(.roundedBorder)
                        .frame(width: 240)
                }
                SecureField(
                    L10n.text("settings.connection_credential", language: settings.language),
                    text: $token
                )
                    .textFieldStyle(.roundedBorder)
            }

            Section(L10n.text("settings.capture.section", language: settings.language)) {
                HStack {
                    Text(L10n.text("settings.screenshot_hotkey", language: settings.language))
                    SettingsHelpButton(
                        text: L10n.text("settings.hotkey.help", language: settings.language)
                    )
                    Spacer()
                    HotKeyRecorder(
                        hotKey: $settings.hotKey,
                        language: settings.language,
                        onChange: controller.persistHotKey,
                        onRecordingChanged: controller.setHotKeyRecording
                    )
                        .frame(width: 170, height: 28)
                }
                if !settings.hotKeyRegistrationError.isEmpty {
                    Text(settings.hotKeyRegistrationError)
                        .font(.caption)
                        .foregroundStyle(.red)
                }
            }

            HStack {
                Spacer()
                Button(L10n.text("settings.save", language: settings.language)) {
                    if controller.saveSettings(serverAddress: serverAddress, token: token) {
                        loadConnection()
                    }
                }
                .keyboardShortcut(.defaultAction)
            }
        }
        .formStyle(.grouped)
        .frame(width: 500, height: 480)
        .padding()
        .onAppear {
            loadConnection()
            launchAtLogin.refresh()
        }
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            launchAtLogin.refresh()
        }
    }

    private func loadConnection() {
        serverAddress = settings.serverAddress
        token = settings.token
    }
}

private struct SettingsHelpButton: View {
    let text: String
    @State private var isHovered = false
    @State private var isExpanded = false

    var body: some View {
        Button {
            isExpanded.toggle()
        } label: {
            Image(systemName: "info.circle")
                .foregroundStyle(isHovered || isExpanded ? Color.accentColor : Color.secondary)
                .frame(width: 18, height: 18)
                .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .accessibilityLabel(text)
        .onHover { hovering in
            isHovered = hovering
        }
        .popover(isPresented: helpPresented, arrowEdge: .bottom) {
            Text(text)
                .font(.callout)
                .frame(width: 220, alignment: .leading)
                .fixedSize(horizontal: false, vertical: true)
                .padding(12)
        }
    }

    private var helpPresented: Binding<Bool> {
        Binding(
            get: { isHovered || isExpanded },
            set: { presented in
                guard !presented else { return }
                isHovered = false
                isExpanded = false
            }
        )
    }
}
