import Foundation
import SwiftUI
import ServiceManagement

/// App model: holds connection settings and power state, and runs actions.
@MainActor
final class AppModel: ObservableObject {
    @AppStorage("idrac.host") var host: String = ""
    @AppStorage("idrac.username") var username: String = "root"

    @Published var password: String = Keychain.loadPassword()
    @Published private(set) var powerState: PowerState = .unknown
    @Published private(set) var statusMessage: String = "Not connected"
    @Published private(set) var isBusy: Bool = false
    @Published private(set) var previewImage: NSImage?
    @Published private(set) var previewMessage: String?

    /// Whether the app is registered to launch at login.
    @Published var launchAtLogin: Bool = SMAppService.mainApp.status == .enabled {
        didSet { updateLaunchAtLogin(launchAtLogin) }
    }

    private var client: IDRACClient {
        IDRACClient(host: host, username: username, password: password)
    }

    var isConfigured: Bool {
        !host.isEmpty && !username.isEmpty && !password.isEmpty
    }

    func savePassword() {
        Keychain.savePassword(password)
    }

    /// Registers or unregisters the app as a login item.
    private func updateLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                }
            }
        } catch {
            statusMessage = "Login item error: \(error.localizedDescription)"
            // Reflect the real state if the change failed.
            launchAtLogin = SMAppService.mainApp.status == .enabled
        }
    }

    /// Refreshes the server's power state.
    func refreshStatus() async {
        guard isConfigured else {
            statusMessage = "Fill in the connection settings"
            powerState = .unknown
            return
        }
        isBusy = true
        do {
            powerState = try await client.fetchPowerState()
            statusMessage = "State: \(powerState.label)"
        } catch {
            powerState = .unknown
            statusMessage = error.localizedDescription
        }
        // Unblock the buttons as soon as the power state is known; the screen
        // preview is best-effort and can keep loading in the background.
        isBusy = false
        await refreshPreview()
    }

    /// Fetches the server screen preview (best-effort — does not affect power state).
    func refreshPreview() async {
        guard isConfigured else {
            previewImage = nil
            previewMessage = nil
            return
        }
        do {
            let data = try await client.fetchScreenPreview()
            if let image = NSImage(data: data) {
                previewImage = image
                previewMessage = nil
            } else {
                previewMessage = "No preview"
            }
        } catch {
            // The preview may be unavailable (server off, no iDRAC Enterprise license).
            previewImage = nil
            previewMessage = powerState == .off ? "Server is off" : "Preview unavailable"
        }
    }

    /// Powers the server on.
    func powerOn() async {
        await performAction(.on, pending: "Powering on…")
    }

    /// Hard power-off of the server (cuts the power).
    func forceOff() async {
        await performAction(.forceOff, pending: "Powering off…")
    }

    /// Graceful shutdown — sends an ACPI shutdown signal to the OS.
    func shutdown() async {
        await performAction(.gracefulShutdown, pending: "Shutting down…")
    }

    private func performAction(_ type: ResetType, pending: String) async {
        guard isConfigured else {
            statusMessage = "Fill in the connection settings"
            return
        }
        isBusy = true
        statusMessage = pending
        defer { isBusy = false }
        do {
            try await client.sendReset(type)
            statusMessage = "Command sent. Refreshing…"
            // Brief pause so iDRAC can change state, then read it back.
            try? await Task.sleep(nanoseconds: 3_000_000_000)
            powerState = try await client.fetchPowerState()
            statusMessage = "State: \(powerState.label)"
        } catch {
            statusMessage = error.localizedDescription
        }
    }
}
