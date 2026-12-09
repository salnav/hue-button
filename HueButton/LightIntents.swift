import AppIntents

/// Runs from the Action button, Siri, Shortcuts or Control Center without opening the app.
struct ToggleLightIntent: AppIntent {
    static var title: LocalizedStringResource = "Toggle Light"
    static var description = IntentDescription("Turns your Hue light on or off over Bluetooth.")
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        let on = try await SavedLight.run(.toggle)
        return .result(dialog: on ? "Light on" : "Light off")
    }
}

struct TurnLightOnIntent: AppIntent {
    static var title: LocalizedStringResource = "Turn Light On"
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        _ = try await SavedLight.run(.on)
        return .result(dialog: "Light on")
    }
}

struct TurnLightOffIntent: AppIntent {
    static var title: LocalizedStringResource = "Turn Light Off"
    static var openAppWhenRun: Bool = false

    func perform() async throws -> some IntentResult & ProvidesDialog {
        _ = try await SavedLight.run(.off)
        return .result(dialog: "Light off")
    }
}

/// Makes the actions show up in the Action button settings and Siri with no setup.
struct HueButtonShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(
            intent: ToggleLightIntent(),
            phrases: ["Toggle \(.applicationName)", "Toggle the light with \(.applicationName)"],
            shortTitle: "Toggle Light",
            systemImageName: "lightbulb"
        )
        AppShortcut(
            intent: TurnLightOnIntent(),
            phrases: ["Turn on \(.applicationName)", "Turn the light on with \(.applicationName)"],
            shortTitle: "Light On",
            systemImageName: "lightbulb.fill"
        )
        AppShortcut(
            intent: TurnLightOffIntent(),
            phrases: ["Turn off \(.applicationName)", "Turn the light off with \(.applicationName)"],
            shortTitle: "Light Off",
            systemImageName: "lightbulb.slash"
        )
    }
}
