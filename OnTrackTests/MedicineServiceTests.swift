import XCTest
import SwiftData
@testable import OnTrack

final class MedicineServiceTests: XCTestCase {
    private let cal = Calendar.current
    private func at(_ hour: Int, _ minute: Int = 0, day: Int = 10) -> Date {
        cal.date(from: DateComponents(year: 2026, month: 6, day: day, hour: hour, minute: minute))!
    }

    func testRepeatScanRules() {
        let check = { MedicineService.check(doses: $0, timesPerDay: $1, now: $2) }
        XCTAssertEqual(check([], 1, at(8)), .ok)
        XCTAssertEqual(check([at(8)], 2, at(8, 1)), .justLogged(at(8)))
        XCTAssertEqual(check([at(8)], 2, at(8, 2)), .ok)
        XCTAssertEqual(check([at(8)], 1, at(9)), .limitReached(count: 1, last: at(8)))
        XCTAssertEqual(check([at(8, day: 9)], 1, at(8)), .ok, "yesterday's dose doesn't count today")
        XCTAssertEqual(check([at(8), at(9)], 0, at(10)), .ok, "as-needed has no limit")
        XCTAssertEqual(check([at(8)], 0, at(8, 1)), .justLogged(at(8)))
    }

    func testReminderSkippedOnlyOnCompletedDay() {
        let plan = MedicineService.plan([.init(id: "A", name: "A", reminderMinutes: 540, doneToday: true)],
                                        pesterStart: nil, now: at(7))
        XCTAssertEqual(plan.first?.date, at(9, day: 11))
        XCTAssertEqual(plan.count, 13)
    }

    func testPesterRunsEvery20MinutesUntilMidnightForWhatIsLeft() {
        let plan = MedicineService.plan([.init(id: "A", name: "A", reminderMinutes: nil, doneToday: true),
                                         .init(id: "B", name: "B", reminderMinutes: nil, doneToday: false)],
                                        pesterStart: 20 * 60, now: at(20, 5))
        let today = plan.filter { cal.isDate($0.date, inSameDayAs: at(0)) }
        XCTAssertEqual(today.first?.date, at(20, 20))
        XCTAssertEqual(today.last?.date, at(23, 40))
        XCTAssertTrue(today.allSatisfy { $0.body == "B" })
        XCTAssertEqual(plan.first { $0.date == at(20, day: 11) }?.body, "A, B")
    }

    func testPesterStopsWhenAllLoggedToday() {
        let plan = MedicineService.plan([.init(id: "A", name: "A", reminderMinutes: nil, doneToday: true)],
                                        pesterStart: 20 * 60, now: at(19))
        XCTAssertEqual(plan.first?.date, at(20, day: 11))
    }

    func testSlotLimitKeepsDailyRemindersAndAFullPesterDay() {
        let meds = (0..<3).map { MedicineService.Due(id: "M\($0)", name: "M\($0)", reminderMinutes: 540, doneToday: false) }
        for start in [MedicineService.earliestPesterStart, 9 * 60, 20 * 60] {
            let plan = MedicineService.plan(meds, pesterStart: start, now: at(0, 1))
            XCTAssertLessThanOrEqual(plan.count, MedicineService.slotLimit)
            XCTAssertTrue(plan.contains { $0.date == at(9, day: 11) && $0.title == "M2" })
            XCTAssertTrue(plan.contains { $0.date == at(23, 40) }, "today's pestering must not be cut short")
        }
    }

    func testTodayIsNeverCutShortWithManyReminders() {
        let meds = (0..<5).map { MedicineService.Due(id: "M\($0)", name: "M\($0)", reminderMinutes: 540, doneToday: false) }
        let plan = MedicineService.plan(meds, pesterStart: MedicineService.earliestPesterStart, now: at(0, 1))
        let today = plan.filter { cal.isDate($0.date, inSameDayAs: at(0)) }
        XCTAssertEqual(today.count, 5 + 54)
        XCTAssertEqual(today.last?.date, at(23, 40))
        XCTAssertLessThanOrEqual(plan.count, MedicineService.slotLimit)
        XCTAssertEqual(Set(plan.map(\.identifier)).count, plan.count, "identifiers must be unique")
    }

    func testDeliveredReminderStaysUntilItsOwnMedicineIsLogged() {
        let outdated = { MedicineService.isOutdated(medicineIDs: $0, delivered: $1, stillDue: ["B"], now: self.at(9, 5)) }
        XCTAssertTrue(outdated(["A"], at(9)))
        XCTAssertFalse(outdated(["B"], at(9)), "logging A must not clear B's reminder")
        XCTAssertTrue(outdated(["A", "B"], at(9)), "a combined reminder naming A is out of date")
        XCTAssertTrue(outdated(["B"], at(9, day: 9)), "yesterday's reminder")
    }

    @MainActor
    func testLoggingCountsTodayAndDeletingMedicineDeletesHistory() throws {
        let container = try ModelContainer(for: OnTrackApp.schema, configurations:
            ModelConfiguration(schema: OnTrackApp.schema, isStoredInMemoryOnly: true, cloudKitDatabase: .none))
        let context = container.mainContext
        let medicine = Medicine(name: "A")
        context.insert(medicine)
        try MedicineService.log(medicine, in: context)
        XCTAssertEqual(medicine.count(on: Date()), 1)
        context.delete(medicine)
        try context.save()
        XCTAssertEqual(try context.fetchCount(FetchDescriptor<MedicineDose>()), 0)
    }
}
