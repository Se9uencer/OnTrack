import SwiftUI
import SwiftData
import Charts

struct TodayView: View {
    @Query private var profiles: [UserProfile]
    @Query(sort: \BodyWeightEntry.date, order: .reverse) private var weights: [BodyWeightEntry]
    @Query(sort: \DiaryEntry.date) private var allEntries: [DiaryEntry]
    @Query(sort: \WorkoutSession.date, order: .reverse) private var sessions: [WorkoutSession]
    @Query(sort: \Medicine.createdAt) private var medicines: [Medicine]
    @Query private var faithEntries: [FaithLogEntry]
    @AppStorage("useMetric") private var useMetric = false
    @AppStorage("faithTradition") private var faithTradition = ""
    @State private var showSettings = false
    @State private var showSources = false
    @State private var showingTour = false
    @AppStorage("tourVersionSeen") private var tourVersionSeen = 0
    @AppStorage("tourResumeIndex") private var tourResumeIndex = -1
    @StateObject private var router = TabRouter.shared

    var body: some View {
        NavigationStack {
            ScrollView {
                VStack(spacing: 16) {
                    caloriesHero
                    macroRow
                    recentlyEaten
                    if !medicines.isEmpty { medicineCard }
                    weightCard
                    workoutCard
                    if !faithTradition.isEmpty { faithCard }
                    if tourResumeIndex >= 0 {
                        continueTourCard
                    } else if tourVersionSeen < TourSlides.currentVersion {
                        tourCard
                    }
                }
                .padding()
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Today")
            .toolbar {
                Button { showSettings = true } label: {
                    Image(systemName: "gearshape.fill")
                }
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .sheet(isPresented: $showSources) {
                NavigationStack { SourcesView() }
            }
            .fullScreenCover(isPresented: $showingTour) {
                TourView(startAt: max(tourResumeIndex, 0))
            }
            .onAppear { handleDeepLink(router.pendingDeepLink) }
            .onChange(of: router.pendingDeepLink) { _, link in handleDeepLink(link) }
            .onChange(of: router.pendingTourOpen) { _, isPending in
                guard isPending else { return }
                router.pendingTourOpen = false
                showingTour = true
            }
        }
    }

    /// Consumes the "open Settings" tour deep link. Clears the intent immediately so
    /// it never re-fires on a later, unrelated visit to this tab.
    private func handleDeepLink(_ link: TourDeepLink?) {
        guard link == .settings else { return }
        router.pendingDeepLink = nil
        showSettings = true
    }

    // MARK: Feature tour

    private var tourCard: some View {
        Button {
            tourVersionSeen = TourSlides.currentVersion
            showingTour = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "sparkles")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("New here?")
                        .font(.subheadline.bold())
                    Text("Take a quick tour of what OnTrack can do.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding()
            .frame(maxWidth: .infinity)
            .card()
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            Button {
                tourVersionSeen = TourSlides.currentVersion
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(10)
        }
    }

    private var continueTourCard: some View {
        Button {
            showingTour = true
        } label: {
            HStack(spacing: 12) {
                Image(systemName: "arrow.uturn.forward.circle.fill")
                    .font(.title2)
                    .foregroundStyle(Color.accentColor)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Continue the tour")
                        .font(.subheadline.bold())
                    Text("Pick up right where you left off.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding()
            .frame(maxWidth: .infinity)
            .card()
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            Button {
                tourResumeIndex = -1
            } label: {
                Image(systemName: "xmark.circle.fill")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(10)
        }
    }

    // MARK: Nutrition data

    private var todayEntries: [DiaryEntry] {
        allEntries.filter { Calendar.current.isDateInToday($0.date) }
    }

    private var weightKg: Double { weights.first?.weightKg ?? 70 }

    private var calTarget: Double {
        profiles.first.map { Calculations.calorieTarget(profile: $0, weightKg: weightKg) } ?? 2000
    }

    private var macroTarget: (protein: Double, carbs: Double, fat: Double) {
        profiles.first.map { Calculations.macroTargets(profile: $0, weightKg: weightKg) } ?? (150, 250, 65)
    }

    private func fraction(_ eaten: Double, _ target: Double) -> Double {
        target > 0 ? min(eaten / target, 1) : 0
    }

    // MARK: Calories hero

    private var caloriesHero: some View {
        let consumed = todayEntries.reduce(0) { $0 + $1.calories }
        let left = calTarget - consumed
        let over = left < 0
        return Button { TabRouter.shared.selected = .diet } label: {
            HStack {
                VStack(alignment: .leading, spacing: 4) {
                    Text("\(Int(abs(left)))")
                        .font(.system(size: 42, weight: .bold, design: .rounded))
                        .contentTransition(.numericText())
                    Text(over ? "Calories over" : "Calories left")
                        .font(.subheadline).foregroundStyle(.secondary)
                }
                Spacer()
                ProgressRing(fraction: fraction(consumed, calTarget),
                             color: over ? .red : .accentColor, lineWidth: 10) {
                    Image(systemName: "flame.fill").font(.title2).foregroundStyle(.secondary)
                }
                .frame(width: 92, height: 92)
            }
            .padding()
            .frame(maxWidth: .infinity)
            .card()
        }
        .buttonStyle(.plain)
        .overlay(alignment: .topTrailing) {
            Button { showSources = true } label: {
                Image(systemName: "info.circle")
                    .font(.caption)
                    .foregroundStyle(.tertiary)
            }
            .padding(10)
        }
    }

    // MARK: Macro rings

    private var macroRow: some View {
        let protein = todayEntries.reduce(0) { $0 + $1.protein }
        let carbs = todayEntries.reduce(0) { $0 + $1.carbs }
        let fat = todayEntries.reduce(0) { $0 + $1.fat }
        let t = macroTarget
        return HStack(spacing: 12) {
            MacroRingCard(title: "Protein left", left: t.protein - protein,
                          fraction: fraction(protein, t.protein), icon: "bolt.fill", color: .red)
            MacroRingCard(title: "Carbs left", left: t.carbs - carbs,
                          fraction: fraction(carbs, t.carbs), icon: "leaf.fill", color: .orange)
            MacroRingCard(title: "Fats left", left: t.fat - fat,
                          fraction: fraction(fat, t.fat), icon: "drop.fill", color: .blue)
        }
    }

    // MARK: Recently eaten

    private var recentlyEaten: some View {
        VStack(alignment: .leading, spacing: 10) {
            Text("Recently eaten").font(.headline)
                .frame(maxWidth: .infinity, alignment: .leading)
            if todayEntries.isEmpty {
                Text("Nothing logged yet today. Tap + on the Diet tab to add a meal.")
                    .font(.subheadline).foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .padding().card()
            } else {
                ForEach(Array(todayEntries.reversed())) { entry in
                    Button { TabRouter.shared.selected = .diet } label: {
                        RecentlyEatenRow(entry: entry)
                    }
                    .buttonStyle(.plain)
                }
            }
        }
    }

    // MARK: Weight

    private var loggedWeightToday: Bool {
        weights.contains { Calendar.current.isDateInToday($0.date) }
    }

    private var weightCard: some View {
        Button { TabRouter.shared.selected = .weight } label: {
            HStack(spacing: 12) {
                Image(systemName: loggedWeightToday ? "checkmark.circle.fill" : "scalemass.fill")
                    .font(.title2)
                    .foregroundStyle(loggedWeightToday ? .green : .orange)
                if loggedWeightToday, let latest = weights.first {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Weighed in today")
                            .font(.subheadline.bold())
                            .foregroundStyle(.green)
                        Text("\(Units.kgToDisplay(latest.weightKg, metric: useMetric), format: .number.precision(.fractionLength(1))) \(Units.weightLabel(metric: useMetric)) · \(latest.date.formatted(date: .omitted, time: .shortened))")
                            .font(.caption).foregroundStyle(.secondary)
                    }
                    Spacer()
                    sparkline
                } else {
                    VStack(alignment: .leading, spacing: 2) {
                        Text("Weigh yourself today")
                            .font(.subheadline.bold())
                        if let latest = weights.first {
                            Text("Last: \(Units.kgToDisplay(latest.weightKg, metric: useMetric), format: .number.precision(.fractionLength(1))) \(Units.weightLabel(metric: useMetric)) on \(latest.date.formatted(date: .abbreviated, time: .omitted))")
                                .font(.caption).foregroundStyle(.secondary)
                        } else {
                            Text("Tap to log your first weigh-in")
                                .font(.caption).foregroundStyle(.secondary)
                        }
                    }
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
            }
            .padding()
            .frame(maxWidth: .infinity)
            .card()
        }
        .buttonStyle(.plain)
    }

    private var sparkline: some View {
        let recent = Array(weights.prefix(14)).reversed()
        return Chart(recent) { entry in
            LineMark(x: .value("Date", entry.date), y: .value("Weight", entry.weightKg))
                .interpolationMethod(.monotone)
        }
        .chartXAxis(.hidden)
        .chartYAxis(.hidden)
        .chartYScale(domain: .automatic(includesZero: false))
        .frame(width: 100, height: 40)
    }

    // MARK: Workout

    private var workoutCard: some View {
        Button { TabRouter.shared.selected = .workout } label: {
            VStack(alignment: .leading, spacing: 2) {
                if let last = sessions.first(where: { !$0.isPlanned && $0.kind == "workout" && $0.date <= Date() }) {
                    let daysAgo = Calendar.current.dateComponents([.day], from: last.date, to: Date()).day ?? 0
                    Text(Calendar.current.isDateInToday(last.date)
                         ? "Trained today: \(last.templateName ?? "Freeform") ✓"
                         : "Last workout: \(last.templateName ?? "Freeform")")
                        .font(.subheadline.bold())
                    Text(daysAgo == 0 ? "Nice work." : "\(daysAgo) day\(daysAgo == 1 ? "" : "s") ago — tap to start one")
                        .font(.caption).foregroundStyle(.secondary)
                } else {
                    Text("No workouts yet — tap to start").foregroundStyle(.secondary)
                }
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding()
            .card()
        }
        .buttonStyle(.plain)
    }

    // MARK: Medicine

    private var medicineCard: some View {
        VStack(spacing: 12) {
            NavigationLink { MedicineView() } label: {
                HStack {
                    Text("Medicine").font(.headline)
                    Spacer()
                    Image(systemName: "chevron.right").foregroundStyle(.tertiary)
                }
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            ForEach(medicines) { MedicineRow(medicine: $0) }
        }
        .padding()
        .card()
    }

    // MARK: Faith

    private var fardPrayedToday: Int {
        faithEntries.filter {
            Calendar.current.isDateInToday($0.day) &&
            $0.itemKey.hasPrefix("fard.") &&
            ($0.status == "onTime" || $0.status == "late")
        }.count
    }

    private var faithCard: some View {
        let count = fardPrayedToday
        let complete = count == 5
        return Button { TabRouter.shared.selected = .faith } label: {
            HStack(spacing: 12) {
                Image(systemName: complete ? "checkmark.circle.fill" : "moon.stars.fill")
                    .font(.title2)
                    .foregroundStyle(complete ? .green : .orange)
                VStack(alignment: .leading, spacing: 2) {
                    Text("Prayers")
                        .font(.subheadline.bold())
                        .foregroundStyle(complete ? .green : .primary)
                    Text("\(count)/5 prayed")
                        .font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Image(systemName: "chevron.right").foregroundStyle(.tertiary)
            }
            .padding()
            .frame(maxWidth: .infinity)
            .card()
        }
        .buttonStyle(.plain)
    }
}

// MARK: - Dashboard components

/// One logged-food row for the "Recently eaten" list.
private struct RecentlyEatenRow: View {
    let entry: DiaryEntry

    var body: some View {
        HStack(spacing: 12) {
            FoodThumbnail(imageFilename: entry.food?.imageFilename, source: entry.food?.source)
            VStack(alignment: .leading, spacing: 4) {
                HStack {
                    Text(entry.food?.name ?? "Food").font(.subheadline.bold()).lineLimit(1)
                    Spacer()
                    Text(entry.date.formatted(date: .omitted, time: .shortened))
                        .font(.caption).foregroundStyle(.secondary)
                }
                HStack(spacing: 4) {
                    Image(systemName: "flame.fill").font(.caption2).foregroundStyle(.secondary)
                    Text("\(Int(entry.calories)) cal").font(.subheadline)
                }
                HStack(spacing: 12) {
                    macroChip("bolt.fill", .red, entry.protein)
                    macroChip("leaf.fill", .orange, entry.carbs)
                    macroChip("drop.fill", .blue, entry.fat)
                }
            }
        }
        .padding()
        .frame(maxWidth: .infinity)
        .card()
    }

    private func macroChip(_ icon: String, _ color: Color, _ grams: Double) -> some View {
        HStack(spacing: 3) {
            Image(systemName: icon).font(.caption2).foregroundStyle(color)
            Text("\(Int(grams))g").font(.caption).foregroundStyle(.secondary)
        }
    }
}
