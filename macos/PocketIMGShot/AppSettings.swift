import Combine
import Carbon.HIToolbox
import Darwin
import Foundation

private struct StoredSettings: Codable {
    let schemaVersion: Int?
    let serverAddress: String
    let token: String
    let hotKeyCode: UInt32
    let hotKeyModifiers: UInt
    let hotKeyLabel: String
    let annotationStyle: AnnotationStylePreferences?
    let language: AppLanguage?
}

private struct SettingsStore {
    let fileURL: URL

    static var defaultURL: URL {
        let base = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first ?? FileManager.default.homeDirectoryForCurrentUser
            .appendingPathComponent("Library/Application Support", isDirectory: true)
        return base
            .appendingPathComponent("PocketIMGShot", isDirectory: true)
            .appendingPathComponent("settings.json", isDirectory: false)
    }

    func load() throws -> StoredSettings? {
        guard FileManager.default.fileExists(atPath: fileURL.path) else { return nil }
        return try JSONDecoder().decode(StoredSettings.self, from: Data(contentsOf: fileURL))
    }

    func save(_ value: StoredSettings) throws {
        let directory = fileURL.deletingLastPathComponent()
        try FileManager.default.createDirectory(
            at: directory,
            withIntermediateDirectories: true,
            attributes: [.posixPermissions: 0o700]
        )
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o700],
            ofItemAtPath: directory.path
        )
        // Publish the new settings only after the file permissions are in place.
        let temporary = directory.appendingPathComponent(".settings-\(UUID().uuidString).tmp")
        defer { try? FileManager.default.removeItem(at: temporary) }
        try JSONEncoder().encode(value).write(to: temporary, options: .withoutOverwriting)
        try FileManager.default.setAttributes(
            [.posixPermissions: 0o600],
            ofItemAtPath: temporary.path
        )
        guard rename(temporary.path, fileURL.path) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
    }
}

struct ServiceConfiguration: Equatable, Sendable {
    let baseURL: URL
    let token: String

    static func validated(serverAddress: String, token: String) throws -> Self {
        let url = try normalizeBaseURL(serverAddress)
        let normalizedToken = token.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !normalizedToken.isEmpty else { throw SettingsError.missingToken }
        return Self(baseURL: url, token: normalizedToken)
    }

    static func normalizeBaseURL(_ rawValue: String) throws -> URL {
        let trimmed = rawValue.trimmingCharacters(in: .whitespacesAndNewlines)
        guard var components = URLComponents(string: trimmed),
              let scheme = components.scheme?.lowercased(),
              scheme == "https" || scheme == "http",
              components.host?.isEmpty == false,
              components.user == nil,
              components.password == nil,
              components.query == nil,
              components.fragment == nil else {
            throw SettingsError.invalidServerAddress
        }
        let path = components.path.trimmingCharacters(in: CharacterSet(charactersIn: "/"))
        guard path.isEmpty else {
            throw SettingsError.serverAddressHasPath
        }
        components.path = ""
        guard let url = components.url else {
            throw SettingsError.invalidServerAddress
        }
        return url
    }
}

enum SettingsError: LocalizedError, AppLocalizedError {
    case invalidServerAddress
    case serverAddressHasPath
    case missingToken

    var errorDescription: String? {
        localizedMessage(language: .system)
    }

    func localizedMessage(language: AppLanguage) -> String {
        switch self {
        case .invalidServerAddress:
            return L10n.text("error.invalid_server_address", language: language)
        case .serverAddressHasPath:
            return L10n.text("error.server_address_has_path", language: language)
        case .missingToken:
            return L10n.text("error.missing_token", language: language)
        }
    }
}

@MainActor
final class AppSettings: ObservableObject {
    private static let currentSchemaVersion = 7

    @Published private(set) var serverAddress: String
    @Published private(set) var token: String
    @Published var hotKey: HotKey
    @Published var language: AppLanguage
    @Published var hotKeyRegistrationError = ""
    private(set) var annotationStyle: AnnotationStylePreferences

    private let store: SettingsStore
    private var annotationStyleSaveTask: Task<Void, Never>?

    init(settingsURL: URL? = nil) {
        store = SettingsStore(fileURL: settingsURL ?? SettingsStore.defaultURL)

        if let stored = try? store.load() {
            let storedHotKey = HotKey(
                keyCode: stored.hotKeyCode,
                modifiers: stored.hotKeyModifiers,
                keyLabel: stored.hotKeyLabel
            )
            let shouldMigrateLegacyF2 = stored.schemaVersion == nil
                && storedHotKey.keyCode == UInt32(kVK_F2)
                && storedHotKey.modifiers == 0
                && storedHotKey.keyLabel.uppercased() == "F2"
            let resolvedHotKey = shouldMigrateLegacyF2 ? HotKey.default : storedHotKey
            let storedAnnotationStyle = stored.annotationStyle
            let shouldMigrateDefaultLineWidths = stored.schemaVersion == 2
                && storedAnnotationStyle?.rectangleLineWidth == 3
                && storedAnnotationStyle?.arrowLineWidth == 3
            let resolvedAnnotationStyle: AnnotationStylePreferences
            if shouldMigrateDefaultLineWidths, let storedAnnotationStyle {
                resolvedAnnotationStyle = AnnotationStylePreferences(
                    rectangleLineWidth: AnnotationStylePreferences.default.rectangleLineWidth,
                    arrowLineWidth: AnnotationStylePreferences.default.arrowLineWidth,
                    textFontSize: storedAnnotationStyle.textFontSize,
                    color: storedAnnotationStyle.resolvedColor
                ).normalized
            } else {
                resolvedAnnotationStyle = (storedAnnotationStyle ?? .default).normalized
            }
            serverAddress = stored.serverAddress
            token = stored.token
            hotKey = resolvedHotKey
            annotationStyle = resolvedAnnotationStyle
            language = stored.language ?? .system

            if stored.schemaVersion != Self.currentSchemaVersion
                || shouldMigrateLegacyF2
                || shouldMigrateDefaultLineWidths {
                try? store.save(StoredSettings(
                    schemaVersion: Self.currentSchemaVersion,
                    serverAddress: stored.serverAddress,
                    token: stored.token,
                    hotKeyCode: resolvedHotKey.keyCode,
                    hotKeyModifiers: resolvedHotKey.modifiers,
                    hotKeyLabel: resolvedHotKey.keyLabel,
                    annotationStyle: resolvedAnnotationStyle,
                    language: stored.language ?? .system
                ))
            }
        } else {
            serverAddress = ""
            token = ""
            hotKey = .default
            annotationStyle = .default
            language = .system
        }
    }

    func save(serverAddress: String, token: String) throws {
        let isEmpty = serverAddress.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
            && token.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty
        let configuration: ServiceConfiguration?
        if isEmpty {
            configuration = nil
        } else {
            configuration = try ServiceConfiguration.validated(serverAddress: serverAddress, token: token)
        }
        let address = configuration?.baseURL.absoluteString ?? ""
        let credential = configuration?.token ?? ""
        try store.save(StoredSettings(
            schemaVersion: Self.currentSchemaVersion,
            serverAddress: address,
            token: credential,
            hotKeyCode: hotKey.keyCode,
            hotKeyModifiers: hotKey.modifiers,
            hotKeyLabel: hotKey.keyLabel,
            annotationStyle: annotationStyle,
            language: language
        ))
        self.serverAddress = address
        self.token = credential
    }

    func persistHotKey(_ value: HotKey) {
        hotKey = value
        do {
            let stored = try store.load()
            try store.save(StoredSettings(
                schemaVersion: Self.currentSchemaVersion,
                serverAddress: stored?.serverAddress ?? serverAddress,
                token: stored?.token ?? token,
                hotKeyCode: value.keyCode,
                hotKeyModifiers: value.modifiers,
                hotKeyLabel: value.keyLabel,
                annotationStyle: stored?.annotationStyle ?? annotationStyle,
                language: stored?.language ?? language
            ))
        } catch {
            DiagnosticLog.record(error, phase: "save hotkey")
        }
    }

    func persistLanguage(_ value: AppLanguage) {
        language = value
        do {
            let stored = try store.load()
            try store.save(StoredSettings(
                schemaVersion: Self.currentSchemaVersion,
                serverAddress: stored?.serverAddress ?? serverAddress,
                token: stored?.token ?? token,
                hotKeyCode: stored?.hotKeyCode ?? hotKey.keyCode,
                hotKeyModifiers: stored?.hotKeyModifiers ?? hotKey.modifiers,
                hotKeyLabel: stored?.hotKeyLabel ?? hotKey.keyLabel,
                annotationStyle: stored?.annotationStyle ?? annotationStyle,
                language: value
            ))
        } catch {
            DiagnosticLog.record(error, phase: "save language")
        }
    }

    func updateAnnotationStyle(_ value: AnnotationStylePreferences) {
        annotationStyle = value.normalized
        annotationStyleSaveTask?.cancel()
        annotationStyleSaveTask = Task { @MainActor [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.persistAnnotationStyle()
        }
    }

    func flushAnnotationStyle() {
        annotationStyleSaveTask?.cancel()
        annotationStyleSaveTask = nil
        persistAnnotationStyle()
    }

    private func persistAnnotationStyle() {
        do {
            let stored = try store.load()
            try store.save(StoredSettings(
                schemaVersion: Self.currentSchemaVersion,
                serverAddress: stored?.serverAddress ?? serverAddress,
                token: stored?.token ?? token,
                hotKeyCode: stored?.hotKeyCode ?? hotKey.keyCode,
                hotKeyModifiers: stored?.hotKeyModifiers ?? hotKey.modifiers,
                hotKeyLabel: stored?.hotKeyLabel ?? hotKey.keyLabel,
                annotationStyle: annotationStyle,
                language: stored?.language ?? language
            ))
        } catch {
            DiagnosticLog.record(error, phase: "save annotation style")
        }
    }

    func serviceConfiguration() throws -> ServiceConfiguration {
        try ServiceConfiguration.validated(serverAddress: serverAddress, token: token)
    }

    var hasUploadConfiguration: Bool {
        (try? serviceConfiguration()) != nil
    }
}
