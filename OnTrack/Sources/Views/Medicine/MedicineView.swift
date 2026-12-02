import SwiftUI
import SwiftData
import UserNotifications

// MARK: - Row (Today card + Medicine screen)

struct MedicineRow: View {
    let medicine: Medicine
    @Environment(\.modelContext) private var context
    @Environment(\.scenePhase) private var scenePhase
    @State private var confirmMessage: String?
    @State private var dosesAtPrompt = 0
    @State private var notice: String?

    var body: some View {
        let _ = scenePhase // re-evaluate "today" when the app returns after midnight
        let count = medicine.count(on: Date())
        let done = medicine.timesPerDay > 0 && count >= medicine.timesPerDay
        HStack(spacing: 12) {
            Image(systemName: done ? "checkmark.circle.fill" : "pills.fill")
                .font(.title2)
                .foregroundStyle(done ? .green : .orange)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(medicine.title).font(.subheadline.bold())
                status(count).font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Button("Log") { tapLog() }
                .buttonStyle(.bordered)
                .accessibilityLabel("Log \(medicine.name)")
        }
        .alert("Log another?", isPresented: .init(get: { confirmMessage != nil }, set: { if !$0 { confirmMessage = nil } })) {
            Button("Log") { saveConfirmed() }
            Button("Cancel", role: .cancel) {}
        } message: { Text(confirmMessage ?? "") }
        .alert("Not logged", isPresented: .init(get: { notice != nil }, set: { if !$0 { notice = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(notice ?? "") }
    }

    private func status(_ count: Int) -> Text {
        let last = medicine.doseDates.max()
        if medicine.timesPerDay > 0 {
            let lastToday = last.flatMap { Calendar.current.isDateInToday($0) ? " · \(MedicineService.time($0))" : nil } ?? ""
            return Text("\(count)/\(medicine.timesPerDay) today\(lastToday)")
        }
        guard let last else { return Text("As needed · none logged") }
        return Text("Last taken \(Text(last, style: .relative)) ago")
    }

    private func tapLog() {
        switch MedicineService.check(doses: medicine.doseDates, timesPerDay: medicine.timesPerDay) {
        case .ok: save()
        case .justLogged(let date): notice = "\(medicine.name) was already logged at \(MedicineService.time(date))."
        case .limitReached(let count, let last):
            dosesAtPrompt = medicine.doseDates.count
            confirmMessage = MedicineService.limitMessage(
                name: medicine.name, count: count, timesPerDay: medicine.timesPerDay, last: last)
        }
    }

    /// A sticker scan may have logged a dose while the question was showing.
    private func saveConfirmed() {
        if medicine.doseDates.count > dosesAtPrompt, let last = medicine.doseDates.max() {
            notice = "\(medicine.name) was already logged at \(MedicineService.time(last))."
        } else {
            save()
        }
    }

    private func save() {
        do { try MedicineService.log(medicine, in: context) } catch { notice = error.localizedDescription }
    }
}

// MARK: - Medicine screen

struct MedicineView: View {
    @Query(sort: \Medicine.createdAt) private var medicines: [Medicine]
    @AppStorage(MedicineService.pesterOnKey) private var pesterOn = false
    @AppStorage(MedicineService.pesterStartKey) private var pesterStart = MedicineService.defaultPesterStart
    @State private var adding = false
    @State private var notificationsDenied = false
    @Environment(\.scenePhase) private var scenePhase

    var body: some View {
        Form {
            Section {
                ForEach(medicines) { medicine in
                    MedicineRow(medicine: medicine)
                    NavigationLink("History and settings") { MedicineDetailView(medicine: medicine) }
                        .font(.subheadline)
                        .accessibilityLabel("\(medicine.name) history and settings")
                }
                Button { adding = true } label: { Label("Add medicine", systemImage: "plus") }
            } footer: {
                Text("OnTrack records what you log. It doesn't give dosing or medical advice.")
            }
            if !medicines.isEmpty {
                Section {
                    Toggle("Pester mode", isOn: $pesterOn)
                    if pesterOn {
                        DatePicker("Starts at", selection: $pesterStart.asTime,
                                   in: MedicineService.earliestPesterStart.asTimeToday..., displayedComponents: .hourAndMinute)
                    }
                    if notificationsDenied {
                        Link("Notifications are off. Open Settings", destination: URL(string: UIApplication.openSettingsURLString)!)
                    }
                } header: {
                    Text("Reminders")
                } footer: {
                    Text("Pester mode reminds you every 20 minutes until 11:59 PM, or until every medicine with a daily count is logged. Open OnTrack or log a dose every day or two to keep reminders scheduled.")
                }
                Section("Log with an NFC sticker") {
                    Text(Self.stickerSteps)
                    .font(.subheadline)
                    Link("Open Shortcuts", destination: URL(string: "shortcuts://")!)
                }
            }
        }
        .navigationTitle("Medicine")
        .sheet(isPresented: $adding) {
            MedicineEditView(medicine: nil) { Task { await updateDenied() } }
        }
        .task { await updateDenied() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await updateDenied() } } // back from Settings
        }
        .onChange(of: pesterOn) { _, on in
            Task {
                if on { _ = await NotificationService.shared.requestPermission() }
                await updateDenied()
                MedicineService.refreshReminders()
            }
        }
        .onChange(of: pesterStart) { MedicineService.refreshReminders() }
    }

    /// iOS 27 moved automation triggers inside the shortcut editor.
    private static var stickerSteps: String {
        if #available(iOS 27, *) {
            return """
            1. Open Shortcuts, create a shortcut, and tap Edit.
            2. Add OnTrack's Log Medicine action and pick the medicine.
            3. In Search, choose Automation, then NFC, and scan your sticker.
            4. If asked, choose to run it immediately.
            """
        }
        return """
        1. Open Shortcuts and go to Automation.
        2. Add a new automation and choose NFC.
        3. Scan your sticker and name it.
        4. Choose Run Immediately, then Next.
        5. Create a blank automation, add OnTrack's Log Medicine action, and pick the medicine.
        """
    }

    private func updateDenied() async {
        notificationsDenied = await UNUserNotificationCenter.current().notificationSettings().authorizationStatus == .denied
    }
}

// MARK: - History

private struct MedicineDetailView: View {
    let medicine: Medicine
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var editing = false
    @State private var addingDose = false
    @State private var editingDose: MedicineDose?
    @State private var confirmDelete = false
    @State private var deleteError: String?

    var body: some View {
        let doses = (medicine.doses ?? []).sorted { $0.date > $1.date }
        List {
            Section("Last 7 days") { weekStrip }
            Section("Doses") {
                ForEach(doses) { dose in
                    Button(dose.date.formatted(date: .abbreviated, time: .shortened)) { editingDose = dose }
                        .foregroundStyle(.primary)
                        .accessibilityHint("Edits this dose's time")
                }
                .onDelete { offsets in
                    offsets.map { doses[$0] }.forEach(context.delete)
                    _ = saveDeletion()
                }
                Button { addingDose = true } label: { Label("Add a past dose", systemImage: "plus") }
            }
            Section { Button("Delete medicine", role: .destructive) { confirmDelete = true } }
        }
        .navigationTitle(medicine.name)
        .toolbar { Button("Edit") { editing = true } }
        .sheet(isPresented: $editing) { MedicineEditView(medicine: medicine) }
        .sheet(isPresented: $addingDose) { DoseEditView(medicine: medicine, dose: nil) }
        .sheet(item: $editingDose) { DoseEditView(medicine: medicine, dose: $0) }
        .alert("Delete \(medicine.name)?", isPresented: $confirmDelete) {
            Button("Delete", role: .destructive) {
                context.delete(medicine)
                if saveDeletion() { dismiss() }
            }
            Button("Cancel", role: .cancel) {}
        } message: { Text("Its whole dose history is deleted too. This can't be undone.") }
        .alert("Not deleted", isPresented: .init(get: { deleteError != nil }, set: { if !$0 { deleteError = nil } })) {
            Button("OK", role: .cancel) {}
        } message: { Text(deleteError ?? "") }
    }

    private func saveDeletion() -> Bool {
        do {
            try context.save()
            MedicineService.refreshReminders()
            return true
        } catch {
            context.rollback() // the only way to bring a deleted model back
            deleteError = error.localizedDescription
            return false
        }
    }

    // ponytail: past days are judged by the current times-per-day; snapshot it per dose if that misleads
    private var weekStrip: some View {
        let cal = Calendar.current
        let today = cal.startOfDay(for: Date())
        let days = (0..<7).reversed().compactMap { cal.date(byAdding: .day, value: -$0, to: today) }
        return HStack(spacing: 8) {
            ForEach(days, id: \.self) { day in
                let count = medicine.count(on: day)
                VStack(spacing: 4) {
                    Text(day.formatted(.dateTime.weekday(.narrow))).font(.caption2).foregroundStyle(.secondary)
                    Text("\(count)")
                        .font(.caption.bold())
                        .frame(width: 28, height: 28)
                        .background(color(count, day: day, today: today).opacity(0.3), in: Circle())
                }
                .frame(maxWidth: .infinity)
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("\(day.formatted(.dateTime.weekday(.wide))), \(count)\(medicine.timesPerDay > 0 ? " of \(medicine.timesPerDay)" : "") logged")
            }
        }
    }

    private func color(_ count: Int, day: Date, today: Date) -> Color {
        guard medicine.timesPerDay > 0 else { return count > 0 ? .blue : .gray }
        if count >= medicine.timesPerDay { return .green }
        if count > 0 { return .orange }
        return day < today && day >= Calendar.current.startOfDay(for: medicine.createdAt) ? .red : .gray
    }
}

private struct DoseEditView: View {
    let medicine: Medicine
    let dose: MedicineDose?
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var date: Date
    @State private var error: String?

    init(medicine: Medicine, dose: MedicineDose?) {
        self.medicine = medicine
        self.dose = dose
        _date = State(initialValue: dose?.date ?? Date())
    }

    var body: some View {
        NavigationStack {
            Form {
                DatePicker("Taken", selection: $date, in: ...Date())
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(dose == nil ? "Add dose" : "Edit dose")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) { Button("Save") { save() } }
            }
        }
        .presentationDetents([.medium])
    }

    private func save() {
        do {
            if let dose {
                let oldDate = dose.date
                dose.date = date
                do { try context.save() } catch {
                    dose.date = oldDate // or a later autosave would store the failed edit
                    throw error
                }
                MedicineService.refreshReminders()
            } else {
                try MedicineService.log(medicine, at: date, in: context)
            }
            dismiss()
        } catch { self.error = error.localizedDescription }
    }
}

// MARK: - Add / edit

private struct MedicineEditView: View {
    let medicine: Medicine?
    /// Runs once any permission prompt has been answered.
    let onSaved: () -> Void
    @Environment(\.modelContext) private var context
    @Environment(\.dismiss) private var dismiss
    @State private var name: String
    @State private var doseLabel: String
    @State private var timesPerDay: Int
    @State private var remind: Bool
    @State private var reminderMinutes: Int
    @State private var error: String?

    init(medicine: Medicine?, onSaved: @escaping () -> Void = {}) {
        self.medicine = medicine
        self.onSaved = onSaved
        _name = State(initialValue: medicine?.name ?? "")
        _doseLabel = State(initialValue: medicine?.doseLabel ?? "")
        _timesPerDay = State(initialValue: medicine?.timesPerDay ?? 1)
        _remind = State(initialValue: medicine?.reminderMinutes != nil)
        _reminderMinutes = State(initialValue: medicine?.reminderMinutes ?? 9 * 60)
    }

    private var trimmedName: String { name.trimmingCharacters(in: .whitespacesAndNewlines) }

    var body: some View {
        NavigationStack {
            Form {
                Section {
                    TextField("Name", text: $name)
                    TextField("Dose label, like 500 mg (optional)", text: $doseLabel)
                    Stepper(timesPerDay == 0 ? "As needed" : "\(timesPerDay) per day", value: $timesPerDay, in: 0...12)
                }
                if timesPerDay > 0 {
                    Section {
                        Toggle("Daily reminder", isOn: $remind)
                        if remind {
                            DatePicker("Time", selection: $reminderMinutes.asTime, displayedComponents: .hourAndMinute)
                        }
                    } footer: { Text("Skipped on days when every dose is already logged.") }
                }
                if let error { Text(error).foregroundStyle(.red) }
            }
            .navigationTitle(medicine == nil ? "Add medicine" : "Edit medicine")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
                ToolbarItem(placement: .confirmationAction) {
                    Button("Save") { save() }.disabled(trimmedName.isEmpty)
                }
            }
        }
    }

    private func save() {
        let item = medicine ?? Medicine(name: trimmedName)
        let old = (item.name, item.doseLabel, item.timesPerDay, item.reminderMinutes)
        item.name = trimmedName
        item.doseLabel = doseLabel.trimmingCharacters(in: .whitespacesAndNewlines)
        item.timesPerDay = timesPerDay
        item.reminderMinutes = remind && timesPerDay > 0 ? reminderMinutes : nil
        if medicine == nil { context.insert(item) }
        do { try context.save() } catch {
            if medicine == nil {
                context.delete(item)
            } else { // or a later autosave would store the failed edit
                (item.name, item.doseLabel, item.timesPerDay, item.reminderMinutes) = old
            }
            self.error = error.localizedDescription
            return
        }
        let needsPermission = item.reminderMinutes != nil
        dismiss() // before the permission prompt, so a second tap can't save twice
        Task {
            if needsPermission { _ = await NotificationService.shared.requestPermission() }
            MedicineService.refreshReminders()
            onSaved()
        }
    }
}

// MARK: - Minutes-after-midnight <-> Date for DatePicker

private extension Int {
    var asTimeToday: Date {
        Calendar.current.date(bySettingHour: self / 60, minute: self % 60, second: 0, of: Date()) ?? Date()
    }
}

private extension Binding where Value == Int {
    var asTime: Binding<Date> {
        Binding<Date>(get: { wrappedValue.asTimeToday }, set: {
            let parts = Calendar.current.dateComponents([.hour, .minute], from: $0)
            wrappedValue = (parts.hour ?? 0) * 60 + (parts.minute ?? 0)
        })
    }
}
