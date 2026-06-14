import SwiftUI

/// Contents of the menu shown when the menu bar icon is clicked.
struct MenuView: View {
    @ObservedObject var model: AppModel
    @State private var showSettings = false
    @State private var confirmForceOff = false
    @State private var confirmShutdown = false

    var body: some View {
        VStack(alignment: .leading, spacing: 12) {
            header

            Divider()

            previewSection

            HStack(spacing: 6) {
                Circle()
                    .fill(stateColor)
                    .frame(width: 10, height: 10)
                Text(model.statusMessage)
                    .font(.callout)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
                Spacer()
                if model.isBusy {
                    ProgressView().controlSize(.small)
                }
            }

            HStack(spacing: 8) {
                Button {
                    Task { await model.powerOn() }
                } label: {
                    Label("Power On", systemImage: "power")
                        .frame(maxWidth: .infinity)
                }
                .disabled(model.isBusy || !model.isConfigured || model.powerState == .on)

                Button {
                    confirmShutdown = true
                } label: {
                    Label("Shutdown", systemImage: "power.dotted")
                        .frame(maxWidth: .infinity)
                }
                .disabled(model.isBusy || !model.isConfigured || model.powerState == .off)
                .help("Graceful OS shutdown (ACPI)")
            }

            if confirmShutdown {
                VStack(spacing: 6) {
                    Text("Gracefully shut down the server's OS (ACPI)?")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 8) {
                        Button("Cancel") {
                            confirmShutdown = false
                        }
                        .frame(maxWidth: .infinity)
                        Button {
                            confirmShutdown = false
                            Task { await model.shutdown() }
                        } label: {
                            Text("Shutdown").frame(maxWidth: .infinity)
                        }
                    }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
            }

            if confirmForceOff {
                VStack(spacing: 6) {
                    Text("Force power off? This cuts power immediately, without a clean OS shutdown.")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .fixedSize(horizontal: false, vertical: true)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    HStack(spacing: 8) {
                        Button("Cancel") {
                            confirmForceOff = false
                        }
                        .frame(maxWidth: .infinity)
                        Button(role: .destructive) {
                            confirmForceOff = false
                            Task { await model.forceOff() }
                        } label: {
                            Text("Power Off").frame(maxWidth: .infinity)
                        }
                    }
                }
                .padding(8)
                .background(RoundedRectangle(cornerRadius: 6).fill(Color.primary.opacity(0.06)))
            } else {
                Button(role: .destructive) {
                    confirmForceOff = true
                } label: {
                    Label("Power Off", systemImage: "poweroff")
                        .frame(maxWidth: .infinity)
                }
                .disabled(model.isBusy || !model.isConfigured || model.powerState == .off)
            }

            Button {
                Task { await model.refreshStatus() }
            } label: {
                Label("Refresh status", systemImage: "arrow.clockwise")
                    .frame(maxWidth: .infinity)
            }
            .disabled(model.isBusy || !model.isConfigured)

            Divider()

            Button {
                showSettings.toggle()
            } label: {
                Label(showSettings ? "Hide settings" : "Settings",
                      systemImage: "gearshape")
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
            .buttonStyle(.plain)

            if showSettings {
                settingsForm
            }

            Divider()

            Button("Quit") {
                NSApplication.shared.terminate(nil)
            }
            .keyboardShortcut("q")
        }
        .padding(14)
        .frame(width: 300)
        .task {
            // Runs while the menu is open; cancelled once it closes.
            await model.refreshStatus()
            while !Task.isCancelled {
                try? await Task.sleep(nanoseconds: 5_000_000_000)
                if Task.isCancelled { break }
                await model.refreshPreview()
            }
        }
    }

    /// Server screen preview (Virtual Console Preview).
    private var previewSection: some View {
        ZStack {
            RoundedRectangle(cornerRadius: 6)
                .fill(Color.black)

            if let image = model.previewImage {
                Image(nsImage: image)
                    .resizable()
                    .aspectRatio(contentMode: .fit)
                    .clipShape(RoundedRectangle(cornerRadius: 6))
            } else {
                VStack(spacing: 4) {
                    Image(systemName: "display")
                        .font(.title2)
                    Text(model.previewMessage ?? "No preview")
                        .font(.caption)
                }
                .foregroundStyle(.secondary)
            }
        }
        .frame(height: 160)
        .overlay(alignment: .topTrailing) {
            Button {
                Task { await model.refreshPreview() }
            } label: {
                Image(systemName: "arrow.clockwise.circle.fill")
                    .font(.title3)
                    .symbolRenderingMode(.hierarchical)
            }
            .buttonStyle(.plain)
            .padding(6)
            .disabled(model.isBusy || !model.isConfigured)
            .help("Refresh screen preview")
        }
    }

    private var header: some View {
        HStack {
            Image(systemName: "server.rack")
            Text("iDRAC Controller")
                .font(.headline)
            Spacer()
        }
    }

    private var stateColor: Color {
        switch model.powerState {
        case .on: return .green
        case .off: return .red
        case .unknown: return .gray
        }
    }

    private var settingsForm: some View {
        VStack(alignment: .leading, spacing: 8) {
            TextField("iDRAC address (e.g. 192.168.1.120)", text: $model.host)
                .textFieldStyle(.roundedBorder)
            TextField("Username (e.g. root)", text: $model.username)
                .textFieldStyle(.roundedBorder)
            SecureField("Password", text: $model.password)
                .textFieldStyle(.roundedBorder)
            Toggle("Launch at login", isOn: $model.launchAtLogin)
                .toggleStyle(.checkbox)
            Button("Save and connect") {
                model.savePassword()
                showSettings = false
                Task { await model.refreshStatus() }
            }
            .frame(maxWidth: .infinity)
        }
        .padding(.top, 4)
    }
}
