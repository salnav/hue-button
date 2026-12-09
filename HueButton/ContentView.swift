import SwiftUI

struct ContentView: View {
    @StateObject private var scanner = LightScanner()
    @State private var lightName = SavedLight.name
    @State private var status: String?
    @State private var isOn: Bool?
    @State private var busy = false
    @State private var showAll = false

    var body: some View {
        NavigationStack {
            List {
                lightSection
                findSection
                actionButtonSection
                Section {
                    Text(BuildInfo.summary)
                        .font(.footnote)
                        .foregroundStyle(.secondary)
                }
            }
            .navigationTitle("Hue Button")
            .task { if SavedLight.id != nil { await perform(.read) } }
        }
    }

    // MARK: Sections

    private var lightSection: some View {
        Section("Your light") {
            if let lightName {
                HStack {
                    Image(systemName: isOn == true ? "lightbulb.fill" : "lightbulb")
                        .foregroundStyle(isOn == true ? Color.yellow : Color.secondary)
                        .font(.title2)
                    Text(lightName).font(.headline)
                    Spacer()
                    if busy { ProgressView() }
                }
                HStack(spacing: 12) {
                    commandButton("Toggle", .toggle).buttonStyle(.borderedProminent)
                    commandButton("On", .on).buttonStyle(.bordered)
                    commandButton("Off", .off).buttonStyle(.bordered)
                }
                .frame(maxWidth: .infinity)
            } else {
                Text("No light chosen yet. Tap Find Light below.")
                    .foregroundStyle(.secondary)
            }
            if let status {
                Text(status).font(.footnote).foregroundStyle(.secondary)
            }
        }
    }

    private var findSection: some View {
        Section {
            Button(scanner.isScanning ? "Searching…" : "Find Light") { scanner.start() }
                .disabled(scanner.isScanning)
            if let problem = scanner.problem {
                Text(problem).foregroundStyle(.red)
            }
            ForEach(visibleDevices) { device in
                Button {
                    choose(device)
                } label: {
                    HStack {
                        Image(systemName: device.looksLikeHue ? "lightbulb" : "dot.radiowaves.left.and.right")
                        Text(device.name)
                        Spacer()
                        if device.id == SavedLight.id {
                            Image(systemName: "checkmark").foregroundStyle(.tint)
                        }
                    }
                }
                .foregroundStyle(.primary)
            }
            if !scanner.devices.isEmpty {
                Toggle("Show all Bluetooth devices", isOn: $showAll)
            }
        } header: {
            Text("Find light")
        } footer: {
            Text("Make sure the bulb is powered and nearby. If your light isn't listed, close the Hue app completely and search again.")
        }
    }

    private var actionButtonSection: some View {
        Section("Use the Action button") {
            Text("Settings → Action Button → swipe to **Shortcut** → **Choose a Shortcut** → **Hue Button** → **Toggle Light**.")
            Text("You can also say “Toggle Hue Button” to Siri, or add it to Control Center from the Shortcuts app.")
                .font(.footnote)
                .foregroundStyle(.secondary)
        }
    }

    // MARK: Helpers

    private var visibleDevices: [FoundDevice] {
        showAll ? scanner.devices : scanner.devices.filter(\.looksLikeHue)
    }

    private func commandButton(_ title: String, _ action: LightCommand.Action) -> some View {
        Button(title) { Task { await perform(action) } }
            .disabled(busy)
    }

    private func choose(_ device: FoundDevice) {
        scanner.stop()
        SavedLight.id = device.id
        SavedLight.name = device.name
        lightName = device.name
        Task { await perform(.read) }
    }

    @MainActor
    private func perform(_ action: LightCommand.Action) async {
        busy = true
        defer { busy = false }
        do {
            let on = try await SavedLight.run(action, timeout: 40)
            isOn = on
            status = on ? "Light is on." : "Light is off."
        } catch {
            status = error.localizedDescription
        }
    }
}

enum BuildInfo {
    private static func value(_ key: String) -> String {
        (Bundle.main.object(forInfoDictionaryKey: key) as? String) ?? "?"
    }
    static var summary: String {
        "\(value("BuildLabel")) · \(value("CFBundleShortVersionString")) (\(value("CFBundleVersion")))"
    }
}

#Preview {
    ContentView()
}
