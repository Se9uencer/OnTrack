import AppIntents
import SwiftData

/// The Shortcuts action an NFC sticker's automation runs.
struct LogMedicineIntent: AppIntent {
    static let title: LocalizedStringResource = "Log Medicine"
    static let description = IntentDescription("Records that you took a medicine, without opening OnTrack.")
    static let openAppWhenRun = false

    // The medicine's id as plain text, not an AppEntity: built with Xcode 27.1, an AppEntity value
    // fails on iOS 26.5 ("not a registered AppEntity identifier") and perform() never runs.
    @Parameter(title: "Medicine", optionsProvider: MedicineOptions()) var medicine: String

    static var parameterSummary: some ParameterSummary { Summary("Log \(\.$medicine)") }

    @MainActor
    func perform() async throws -> some IntentResult & ProvidesDialog {
        let context = OnTrackApp.container.mainContext
        let now = Date()
        let item = try find(in: context)
        let dosesBefore = item.doseDates.count
        switch MedicineService.check(doses: item.doseDates, timesPerDay: item.timesPerDay, now: now) {
        case .justLogged(let date):
            return .result(dialog: "\(item.name) was already logged at \(MedicineService.time(date)).")
        case .limitReached(let count, let last):
            // Throws if dismissed, so nothing is logged.
            try await requestConfirmation(actionName: .log, dialog: IntentDialog(stringLiteral:
                MedicineService.limitMessage(name: item.name, count: count, timesPerDay: item.timesPerDay, last: last)))
        case .ok:
            break
        }
        // Looked up again: it may have been deleted while the confirmation was showing.
        let current = try find(in: context)
        // Another scan or the app may have logged a dose meanwhile; the answer didn't cover that one.
        if current.doseDates.count > dosesBefore, let last = current.doseDates.max() {
            return .result(dialog: "\(current.name) was already logged at \(MedicineService.time(last)).")
        }
        try MedicineService.log(current, at: now, in: context)
        // The process can be suspended once this returns, so wait for reminders to update.
        await MedicineService.refreshReminders().value
        let count = current.count(on: now)
        // Explicit type: Xcode 16.4 (CI) can't infer it through the ternary.
        let dialog: IntentDialog = current.timesPerDay > 0
            ? "\(current.name) logged, \(count) of \(current.timesPerDay) today."
            : "\(current.name) logged."
        return .result(dialog: dialog)
    }

    @MainActor
    private func find(in context: ModelContext) throws -> Medicine {
        let id = medicine
        guard let item = try context.fetch(FetchDescriptor<Medicine>(predicate: #Predicate { $0.id == id })).first
        else { throw MedicineMissing() }
        return item
    }
}

private struct MedicineMissing: Error, CustomLocalizedStringResourceConvertible {
    var localizedStringResource: LocalizedStringResource {
        "That medicine is no longer in OnTrack. Nothing was logged."
    }
}

private struct MedicineOptions: DynamicOptionsProvider {
    @MainActor
    func results() async throws -> ItemCollection<String> {
        let medicines = try OnTrackApp.container.mainContext
            .fetch(FetchDescriptor<Medicine>(sortBy: [SortDescriptor(\.createdAt)]))
        return ItemCollection {
            ItemSection(items: medicines.map { IntentItem($0.id, title: "\($0.title)") })
        }
    }
}

/// Lists OnTrack in the Shortcuts app; without this the action is only found by searching in an editor.
struct OnTrackShortcuts: AppShortcutsProvider {
    static var appShortcuts: [AppShortcut] {
        AppShortcut(intent: LogMedicineIntent(),
                    phrases: ["Log medicine in \(.applicationName)"],
                    shortTitle: "Log Medicine",
                    systemImageName: "pills.fill")
    }
}
