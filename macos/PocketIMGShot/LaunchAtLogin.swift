import Combine
import ServiceManagement

protocol LoginItemService {
    var status: SMAppService.Status { get }
    func register() throws
    func unregister() throws
}

extension SMAppService: LoginItemService {}

@MainActor
final class LaunchAtLogin: ObservableObject {
    private let service: LoginItemService
    @Published private(set) var status: SMAppService.Status
    @Published private(set) var updateFailed = false

    init(service: LoginItemService = SMAppService.mainApp) {
        self.service = service
        status = service.status
    }

    func refresh() {
        status = service.status
        updateFailed = false
    }

    func setEnabled(_ enabled: Bool) {
        // System Settings can change the registration while our window is open.
        refresh()
        do {
            if enabled {
                guard status != .enabled, status != .requiresApproval else { return }
                try service.register()
            } else {
                guard status == .enabled || status == .requiresApproval else { return }
                try service.unregister()
            }
        } catch {
            DiagnosticLog.record(error, phase: "update login item")
        }
        status = service.status
        updateFailed = enabled
            ? status != .enabled && status != .requiresApproval
            : status != .notRegistered
    }
}
