import Foundation
import SwiftData
import UserNotifications

/// Logging rules and reminder scheduling, shared by the app's UI and the Shortcuts action.
enum MedicineService {
    static let repeatWindow: TimeInterval = 120

    enum Check: Equatable {
        case ok
        case justLogged(Date)
        case limitReached(count: Int, last: Date)
    }

    /// States only what was logged; never whether another dose is safe.
    static func check(doses: [Date], timesPerDay: Int, now: Date = Date(), calendar: Calendar = .current) -> Check {
        let past = doses.filter { $0 <= now }
        guard let last = past.max() else { return .ok }
        if now.timeIntervalSince(last) < repeatWindow { return .justLogged(last) }
        let today = past.filter { calendar.isDate($0, inSameDayAs: now) }
        if timesPerDay > 0, today.count >= timesPerDay {
            return .limitReached(count: today.count, last: last)
        }
        return .ok
    }

    @MainActor
    static func log(_ medicine: Medicine, at date: Date = Date(), in context: ModelContext) throws {
        let dose = MedicineDose(date: date)
        context.insert(dose)
        dose.medicine = medicine
        do {
            try context.save()
        } catch {
            context.delete(dose) // a dose the user is told failed must not be autosaved later
            throw error
        }
        refreshReminders()
    }

    static func limitMessage(name: String, count: Int, timesPerDay: Int, last: Date) -> String {
        "\(name): already logged \(count) of \(timesPerDay) today, last at \(time(last)). Log another?"
    }

    static func time(_ date: Date) -> String { date.formatted(date: .omitted, time: .shortened) }

    // MARK: Reminder planning (pure)

    struct Due {
        let id: String
        let name: String
        let reminderMinutes: Int? // minutes after midnight
        let doneToday: Bool
    }

    struct Reminder: Equatable {
        let date: Date
        let title: String
        let body: String
        let medicineIDs: [String]

        /// Unique per firing, so a pending reminder never replaces a delivered one.
        var identifier: String {
            "\(MedicineService.idPrefix)\(Int(date.timeIntervalSince1970)).\(medicineIDs.count == 1 && title != pesterTitle ? medicineIDs[0] : "pester")"
        }
    }

    static let idPrefix = "medicine."
    static let pesterTitle = "Still to log"

    /// iOS keeps 64 pending notifications per app; one is left for the rest timer.
    static let slotLimit = 63
    static let pesterInterval = 20
    static let earliestPesterStart = 6 * 60 // a full day from 6 AM still fits in slotLimit

    /// Only medicines with a daily count belong in `medicines`. `pesterStart` is nil when off.
    // ponytail: reminders run dry if the user neither logs nor opens the app past the horizon;
    // a repeating trigger can't skip a completed day. BGAppRefresh could top up if it matters.
    static func plan(_ medicines: [Due], pesterStart: Int?, now: Date = Date(),
                     calendar: Calendar = .current) -> [Reminder] {
        let today = calendar.startOfDay(for: now)
        let days = (0..<14).compactMap { calendar.date(byAdding: .day, value: $0, to: today) }
        func at(_ minutes: Int, on day: Date) -> Date? {
            calendar.date(bySettingHour: minutes / 60, minute: minutes % 60, second: 0, of: day)
                .flatMap { $0 > now ? $0 : nil }
        }

        var daily: [Reminder] = []
        var pester: [Reminder] = []
        let pesterTimes = pesterStart.map { Array(stride(from: $0, to: 24 * 60, by: pesterInterval)) } ?? []
        for day in days {
            let due = medicines.filter { day != today || !$0.doneToday }
            guard !due.isEmpty else { continue }
            for medicine in due {
                if let minutes = medicine.reminderMinutes, let date = at(minutes, on: day) {
                    daily.append(Reminder(date: date, title: medicine.name, body: "Not fully logged today.",
                                          medicineIDs: [medicine.id]))
                }
            }
            let names = due.map(\.name).joined(separator: ", ")
            pester += pesterTimes.compactMap { at($0, on: day) }
                .map { Reminder(date: $0, title: pesterTitle, body: names, medicineIDs: due.map(\.id)) }
        }
        daily.sort { $0.date < $1.date }

        // Today is scheduled in full first, so tonight's pestering is never cut short. What's left
        // goes to later daily reminders, keeping room for two nights of pestering when it fits.
        let isToday = { (reminder: Reminder) in calendar.isDate(reminder.date, inSameDayAs: now) }
        let current = (daily.filter(isToday) + pester.filter(isToday)).prefix(slotLimit)
        let left = slotLimit - current.count
        let reminderCount = medicines.filter { $0.reminderMinutes != nil }.count
        let laterDaily = daily.filter { !isToday($0) }
            .prefix(min(left, max(reminderCount * 2, left - pesterTimes.count * 2)))
        let laterPester = pester.filter { !isToday($0) }.prefix(left - laterDaily.count)
        return (current + laterDaily + laterPester).sorted { $0.date < $1.date }
    }

    // MARK: Scheduling

    @MainActor private static var refreshTask: Task<Void, Never>?

    /// Rebuilds every pending medicine notification. Runs are chained, and each reads the data
    /// when it starts, so the last one always wins.
    @MainActor @discardableResult
    static func refreshReminders() -> Task<Void, Never> {
        let previous = refreshTask
        let task = Task { @MainActor in
            await previous?.value
            // On a read error keep what's scheduled: an empty list would cancel every reminder.
            guard let medicines = try? OnTrackApp.container.mainContext.fetch(FetchDescriptor<Medicine>(
                predicate: #Predicate { $0.timesPerDay > 0 }, sortBy: [SortDescriptor(\.createdAt)])) else { return }
            let defaults = UserDefaults.standard
            let pesterStart = defaults.bool(forKey: pesterOnKey)
                ? (defaults.object(forKey: pesterStartKey) as? Int ?? defaultPesterStart) : nil
            let due = medicines.map {
                Due(id: $0.id, name: $0.name, reminderMinutes: $0.reminderMinutes,
                    doneToday: $0.count(on: Date()) >= $0.timesPerDay)
            }
            let reminders = plan(due, pesterStart: pesterStart)

            let center = UNUserNotificationCenter.current()
            let stillDue = Set(due.filter { !$0.doneToday }.map(\.id))
            let outdated = await center.deliveredNotifications().filter {
                $0.request.identifier.hasPrefix(idPrefix)
                    && isOutdated(medicineIDs: $0.request.content.userInfo[medicineIDsKey] as? [String] ?? [],
                                  delivered: $0.date, stillDue: stillDue)
            }
            center.removeDeliveredNotifications(withIdentifiers: outdated.map(\.request.identifier))

            let wanted = Set(reminders.map(\.identifier))
            let stale = await center.pendingNotificationRequests().map(\.identifier)
                .filter { $0.hasPrefix(idPrefix) && !wanted.contains($0) }
            center.removePendingNotificationRequests(withIdentifiers: stale)
            for reminder in reminders {
                let content = UNMutableNotificationContent()
                content.title = reminder.title
                content.body = reminder.body
                content.sound = .default
                content.userInfo = [medicineIDsKey: reminder.medicineIDs]
                let parts = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: reminder.date)
                try? await center.add(UNNotificationRequest(
                    identifier: reminder.identifier, content: content,
                    trigger: UNCalendarNotificationTrigger(dateMatching: parts, repeats: false)))
            }
        }
        refreshTask = task
        return task
    }

    /// A delivered reminder goes once any medicine it names is logged, or its day is over.
    static func isOutdated(medicineIDs: [String], delivered: Date, stillDue: Set<String>,
                           now: Date = Date(), calendar: Calendar = .current) -> Bool {
        !calendar.isDate(delivered, inSameDayAs: now) || !stillDue.isSuperset(of: medicineIDs)
    }

    private static let medicineIDsKey = "medicineIDs"
    static let pesterOnKey = "medicinePesterOn"
    static let pesterStartKey = "medicinePesterStart"
    static let defaultPesterStart = 20 * 60
}
