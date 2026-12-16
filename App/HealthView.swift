import Charts
import RingCore
import SwiftUI

private func napText(_ n: Night) -> String { String(localized: "Nap · \(Int(n.asleep) >= 3600 ? hours(n.asleep) : "\(Int(n.asleep / 60)) min")") }
func hours(_ t: TimeInterval) -> String { "\(Int(t) / 3600) h \(Int(t) % 3600 / 60) min" }
private func km(_ meters: Int) -> String { "\((Double(meters) / 1000).formatted(.number.precision(.fractionLength(1)))) km" }

enum Metric: String, Hashable, CaseIterable {
    case steps, heart, oxygen, sleep
    var title: String { switch self { case .steps: String(localized: "Steps"); case .heart: String(localized: "Heart rate"); case .oxygen: String(localized: "Blood oxygen"); case .sleep: String(localized: "Sleep") } }
    var icon: String { switch self { case .steps: "figure.walk"; case .heart: "heart.fill"; case .oxygen: "lungs.fill"; case .sleep: "bed.double.fill" } }
    var unit: String { switch self { case .steps: String(localized: "steps"); case .heart: String(localized: "bpm"); case .oxygen: "%"; case .sleep: "" } }
    var color: Color { Color(rawValue) }
    var kind: HealthKind? { switch self { case .steps, .sleep: nil; case .heart: .heart; case .oxygen: .oxygen } }
}

struct HealthView: View {
    @EnvironmentObject private var ring: RingClient
    @EnvironmentObject private var health: HealthStore
    @AppStorage("autoMinutes") private var autoChoice: Int?
    /// Sin elegir nada, el anillo sigue como lo dejo la app original: cada 5 minutos.
    private var auto: Int { autoChoice ?? 5 }
    @State private var path: [Metric] = []

    var body: some View {
        NavigationStack(path: $path) {
            ScrollView {
                VStack(spacing: 14) {
                    ForEach(Metric.allCases, id: \.self) { m in
                        NavigationLink(value: m) { MetricCard(metric: m) }.buttonStyle(.plain)
                    }
                    VStack(alignment: .leading, spacing: 8) {
                        HStack {
                            Text("Automatic readings").font(.headline)
                            Spacer()
                            Picker("Automatic readings", selection: .init(get: { auto }, set: { ring.setAutoMeasure(minutes: $0) })) {
                                Text("Default (5 min)").tag(5); Text("Every 15 min").tag(15); Text("Every 30 min").tag(30); Text("Off").tag(0)
                            }
                            .labelsHidden()
                        }
                        Text("The ring measures heart rate on its own. The more often it does, the more battery it uses.")
                            .font(.footnote).foregroundStyle(.secondary)
                    }
                    .card()
                }
                .padding(.horizontal).padding(.bottom)
            }
            .background(Color(.systemGroupedBackground))
            .navigationTitle("Health")
            .navigationDestination(for: Metric.self) { MetricDetail(metric: $0) }
            .refreshable { ring.refreshHealth(force: true); try? await Task.sleep(for: .seconds(1)) }
        }
        .onAppear {
            ring.refreshHealth()
        }
        .onReceive(NotificationCenter.default.publisher(for: .demo)) { path = ($0.object as? String).flatMap(Metric.init).map { [$0] } ?? [] }
    }
}

private extension View {
    func card() -> some View {
        padding(16).frame(maxWidth: .infinity, alignment: .leading)
            .background(Color(.secondarySystemGroupedBackground), in: .rect(cornerRadius: 20))
    }
}

private struct MetricCard: View {
    let metric: Metric
    @EnvironmentObject private var health: HealthStore

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack {
                Label { Text(metric.title).foregroundStyle(.primary) } icon: { Image(systemName: metric.icon).foregroundStyle(metric.color) }
                    .font(.headline)
                Spacer()
                if let when { Text(when).font(.caption).foregroundStyle(.secondary) }
                Image(systemName: "chevron.right").font(.caption.bold()).foregroundStyle(.tertiary)
            }
            HStack(alignment: .bottom) {
                VStack(alignment: .leading, spacing: 2) {
                    HStack(alignment: .firstTextBaseline, spacing: 4) {
                        Text(value).font(.system(size: metric == .sleep ? 28 : 36, weight: .semibold, design: .rounded)).lineLimit(1).minimumScaleFactor(0.7)
                        Text(metric.unit).font(.subheadline).foregroundStyle(.secondary)
                    }
                    if metric == .steps, let today {
                        Text(km(health.profile.meters(today.steps))).font(.title3.weight(.semibold))
                        Text("\(health.profile.kcal(today.steps)) kcal").font(.caption).foregroundStyle(.secondary)
                    }
                    if let extra { Text(extra).font(.caption).foregroundStyle(.secondary) }
                    if metric == .sleep, let nap = health.nap(on: Date()) { Text(napText(nap)).font(.caption).foregroundStyle(.secondary) }
                }
                Spacer(minLength: 20)
                spark.frame(width: 130, height: 48).accessibilityHidden(true)
            }
        }
        .card()
        .contentShape(.rect)
    }

    private var today: DaySteps? { health.days.last { Calendar.current.isDateInToday($0.day) } }
    private var last: Reading? { metric.kind.flatMap { health.of($0).last } }
    private var night: Night? { health.nights.last }
    /// Mediciones del ultimo dia con datos: se ensena su media, no la ultima lectura suelta.
    private var lastDay: [Reading] {
        guard let kind = metric.kind, let last else { return [] }
        return health.of(kind, since: Calendar.current.startOfDay(for: last.date))
    }
    private var value: String {
        if metric == .sleep { return night.map { hours($0.asleep) } ?? "—" }
        if metric == .steps { return today.map { $0.steps.formatted() } ?? "—" }
        guard !lastDay.isEmpty else { return "—" }
        return Int((Double(lastDay.map(\.value).reduce(0, +)) / Double(lastDay.count)).rounded()).formatted()
    }
    private var when: String? {
        if metric == .steps { return String(localized: "Today") }
        guard let d = metric == .sleep ? night?.day : last?.date else { return nil }
        let today = Calendar.current.isDateInToday(d)
        if metric == .sleep { return today ? String(localized: "Last night") : d.formatted(.dateTime.day().month()) }
        return today ? String(localized: "Today's average") : String(localized: "Average for \(d.formatted(.dateTime.day().month()))")
    }
    private var extra: String? {
        switch metric {
        case .steps: nil
        case .sleep: night.map { String(localized: "From \($0.start.formatted(.dateTime.hour().minute())) to \($0.end.formatted(.dateTime.hour().minute()))") } ?? String(localized: "Wear the ring while you sleep")
        default:
            if let last, let lo = lastDay.map(\.value).min(), let hi = lastDay.map(\.value).max() {
                String(localized: "Between \(lo) and \(hi)\nLatest: \(last.value) at \(last.date.formatted(.dateTime.hour().minute()))")
            } else { String(localized: "No readings") }
        }
    }

    @ViewBuilder private var spark: some View {
        if let kind = metric.kind {
            let r = health.of(kind, since: Date().addingTimeInterval(-86400))
            if r.count > 2 {
                Chart(r) { LineMark(x: .value("Time", $0.date), y: .value("Value", $0.value)).foregroundStyle(metric.color).interpolationMethod(.monotone) }
                    .chartYScale(domain: .automatic(includesZero: false)).chartXAxis(.hidden).chartYAxis(.hidden)
            }
        } else if metric == .sleep {
            if health.nights.count > 1 {
                Chart(health.nights.suffix(7)) {
                    BarMark(x: .value(String(localized: "Day"), $0.day, unit: .day), y: .value("Hours", $0.asleep / 3600), width: .ratio(0.6))
                        .foregroundStyle(metric.color).cornerRadius(3)
                }
                .chartXAxis(.hidden).chartYAxis(.hidden)
            }
        } else if health.days.count > 1 {
            Chart(health.days.suffix(7)) {
                BarMark(x: .value(String(localized: "Day"), $0.day, unit: .day), y: .value(String(localized: "Steps"), $0.steps), width: .ratio(0.6))
                    .foregroundStyle(metric.color).cornerRadius(3)
            }
            .chartXAxis(.hidden).chartYAxis(.hidden)
        }
    }
}

private struct MetricDetail: View {
    enum Range: CaseIterable {
        case day, week, month
        var title: String { switch self { case .day: String(localized: "Day"); case .week: String(localized: "Week"); case .month: String(localized: "Month") } }
    }
    let metric: Metric
    @EnvironmentObject private var ring: RingClient
    @EnvironmentObject private var health: HealthStore
    @State private var range = Range.week
    @State private var picked: Date?

    /// Un punto por medicion (dia) o un resumen por dia (semana y mes).
    private struct Point: Identifiable { let date: Date; let low, high: Int; let mean: Double; var meters = 0; var kcal = 0; var id: Date { date } }

    private var start: Date {
        let today = Calendar.current.startOfDay(for: Date())
        return Calendar.current.date(byAdding: .day, value: range == .day ? 0 : range == .week ? -6 : -29, to: today)!
    }
    private var end: Date { Calendar.current.date(byAdding: .day, value: 1, to: Calendar.current.startOfDay(for: Date()))! }

    private var readings: [Reading] { metric.kind.map { health.of($0, since: start) } ?? [] }
    private var points: [Point] {
        if metric == .steps { return health.days.filter { $0.day >= start }.map { Point(date: $0.day, low: 0, high: $0.steps, mean: Double($0.steps), meters: health.profile.meters($0.steps), kcal: health.profile.kcal($0.steps)) } }
        if metric == .sleep { return health.nights.filter { $0.day >= start }.map { Point(date: $0.day, low: 0, high: Int($0.asleep), mean: $0.asleep) } }
        if range == .day { return readings.map { Point(date: $0.date, low: $0.value, high: $0.value, mean: Double($0.value)) } }
        return Dictionary(grouping: readings) { Calendar.current.startOfDay(for: $0.date) }.map { d, r in
            let v = r.map(\.value)
            return Point(date: d, low: v.min()!, high: v.max()!, mean: Double(v.reduce(0, +)) / Double(v.count))
        }.sorted { $0.date < $1.date }
    }
    private var selected: Point? {
        guard let picked else { return nil }
        if range == .day { return points.min { abs($0.date.timeIntervalSince(picked)) < abs($1.date.timeIntervalSince(picked)) } }
        return points.first { Calendar.current.isDate($0.date, inSameDayAs: picked) }
    }

    var body: some View {
        List {
            Section {
                VStack(alignment: .leading, spacing: 16) {
                    Picker("Period", selection: $range) {
                        ForEach(metric == .steps ? [.week, .month] : Range.allCases, id: \.self) { Text(metric == .sleep && $0 == .day ? String(localized: "Night") : $0.title) }
                    }
                    .pickerStyle(.segmented)
                    headline
                    if points.isEmpty {
                        ContentUnavailableView("No data for this period", systemImage: metric.icon).frame(height: 220)
                    } else if metric == .sleep && range == .day { nightChart.frame(height: 180) }
                    else { chart.frame(height: 220) }
                }
                .padding(.vertical, 6)
            }
            if let kind = metric.kind { Section { measureRow(kind) } }
            if metric == .sleep, let nap = health.nap(on: Date()) {
                Section {
                    LabeledContent(napText(nap), value: "\(nap.start.formatted(.dateTime.hour().minute())) – \(nap.end.formatted(.dateTime.hour().minute()))")
                }
            }
            Section {
                NavigationLink { HistoryList(metric: metric) } label: { Label("Daily history", systemImage: "calendar") }
            } footer: {
                if metric == .sleep { Text("The ring estimates this from movement. It does not include deep or REM sleep stages.") }
            }
        }
        .navigationTitle(metric.title).navigationBarTitleDisplayMode(.inline)
        .onChange(of: range) { picked = nil }
        .sensoryFeedback(.selection, trigger: selected?.date)
    }

    private var headline: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(caption).font(.subheadline).foregroundStyle(.secondary)
            HStack(alignment: .firstTextBaseline, spacing: 4) {
                Text(number).font(.system(size: 40, weight: .semibold, design: .rounded)).contentTransition(.numericText())
                Text(metric.unit).foregroundStyle(.secondary)
            }
            Text(detail).font(.subheadline).foregroundStyle(.secondary)
        }
        .accessibilityElement(children: .combine)
    }

    private var caption: String {
        if metric == .sleep && range == .day {
            guard let n = health.nights.last, n.day >= start else { return String(localized: "Last night: no data") }
            let f = Date.FormatStyle.dateTime.weekday(.abbreviated).day()
            let eve = Calendar.current.date(byAdding: .day, value: -1, to: n.day)!
            return String(localized: "Night of \(eve.formatted(f)) to \(n.day.formatted(f.month()))")
        }
        guard let s = selected else { return metric == .steps ? String(localized: "Daily average") : metric == .sleep ? String(localized: "Nightly average") : String(localized: "Average") }
        return range == .day ? s.date.formatted(.dateTime.hour().minute()) : s.date.formatted(.dateTime.weekday(.wide).day().month())
    }
    private var mean: Double? {
        if let selected { return selected.mean }
        let v = metric.kind == nil ? points.map(\.mean) : readings.map { Double($0.value) }
        return v.isEmpty ? nil : v.reduce(0, +) / Double(v.count)
    }
    private var number: String { mean.map { metric == .sleep ? hours($0) : Int($0.rounded()).formatted() } ?? "—" }
    private var detail: String {
        if metric == .steps {
            let p = selected.map { [$0] } ?? points
            guard !p.isEmpty else { return " " }
            return "\(km(p.map(\.meters).reduce(0, +) / p.count)) · \(p.map(\.kcal).reduce(0, +) / p.count) kcal"
        }
        if metric == .sleep {
            guard range == .day, let n = health.nights.last, n.day >= start else { return " " }
            return String(localized: "From \(n.start.formatted(.dateTime.hour().minute())) to \(n.end.formatted(.dateTime.hour().minute())) · awake \(Int(n.awake / 60)) min")
        }
        let p = selected.map { [$0] } ?? points
        guard let lo = p.map(\.low).min(), let hi = p.map(\.high).max(), lo != hi else { return " " }
        return String(localized: "Between \(lo) and \(hi) \(metric.unit)")
    }

    private var chart: some View {
        Chart {
            ForEach(points) { p in
                if metric.kind == nil {
                    BarMark(x: .value(String(localized: "Day"), p.date, unit: .day), y: .value(metric.title, metric == .sleep ? p.mean / 3600 : p.mean), width: .ratio(0.6))
                        .foregroundStyle(metric.color).cornerRadius(4).opacity(dim(p))
                } else if range == .day {
                    PointMark(x: .value("Time", p.date), y: .value(metric.title, p.mean)).foregroundStyle(metric.color).symbolSize(50).opacity(dim(p))
                } else {
                    BarMark(x: .value(String(localized: "Day"), p.date, unit: .day), yStart: .value("Minimum", Double(p.low) - 0.4), yEnd: .value("Maximum", Double(p.high) + 0.4), width: .fixed(range == .week ? 12 : 6))
                        .foregroundStyle(metric.color).cornerRadius(6).opacity(dim(p))
                }
            }
            if let s = selected {
                RuleMark(x: .value("Selected", s.date, unit: range == .day ? .minute : .day)).foregroundStyle(.secondary.opacity(0.4)).lineStyle(.init(lineWidth: 1))
            }
        }
        .chartXScale(domain: start...end)
        .chartYScale(domain: domain)
        .chartXSelection(value: $picked)
        .chartXAxis {
            switch range {
            case .day: AxisMarks(values: .stride(by: .hour, count: 6)) { AxisGridLine(); AxisValueLabel(format: .dateTime.hour()) }
            case .week: AxisMarks(values: .stride(by: .day)) { AxisValueLabel(format: .dateTime.weekday(.narrow), centered: true) }
            case .month: AxisMarks(values: .stride(by: .day, count: 7)) { AxisGridLine(); AxisValueLabel(format: .dateTime.day().month(.abbreviated)) }
            }
        }
        .chartYAxis { AxisMarks(values: .automatic(desiredCount: 4)) }
    }

    @ViewBuilder private var nightChart: some View {
        if let n = health.nights.last {
            Chart(n.slots) { s in
                BarMark(xStart: .value("From", s.date), xEnd: .value("To", s.date.addingTimeInterval(300)), y: .value("State", name(s.state)), height: .fixed(26))
                    .foregroundStyle(s.state == .awake ? Color.secondary : metric.color.opacity(s.state == .restless ? 0.6 : 1))
            }
            .chartYScale(domain: [name(.awake), name(.restless), name(.asleep)])
            .chartXAxis { AxisMarks(values: .stride(by: .hour, count: 2)) { AxisGridLine(); AxisValueLabel(format: .dateTime.hour()) } }
        }
    }
    private func name(_ s: SleepSlot.State) -> String { switch s { case .asleep: String(localized: "Asleep"); case .restless: String(localized: "Restless"); case .awake: String(localized: "Awake") } }

    private func dim(_ p: Point) -> Double { selected == nil || selected?.date == p.date ? 1 : 0.35 }
    private var domain: ClosedRange<Double> {
        let lo = Double(points.map(\.low).min() ?? 0), hi = Double(points.map(\.high).max() ?? 1)
        return switch metric {
        case .steps: 0...max(hi * 1.1, 1000)
        case .sleep: 0...max(hi / 3600 + 1, 8)
        case .heart: min(lo - 5, 50)...max(hi + 5, 110)
        case .oxygen: min(lo - 1, 90)...100.5
        }
    }

    @ViewBuilder private func measureRow(_ kind: HealthKind) -> some View {
        if ring.measuring == kind {
            HStack(spacing: 12) {
                Image(systemName: metric.icon).foregroundStyle(metric.color).symbolEffect(.pulse)
                VStack(alignment: .leading) {
                    Text("Measuring…").font(.headline)
                    Text("This can take a minute. Keep your hand still.").font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Button("Stop") { ring.stopMeasuring() }
            }
        } else {
            Button("Measure now", systemImage: metric.icon) { ring.measure(kind) }
                .disabled(ring.status != .ready || ring.measuring != nil)
            if ring.status != .ready { Text("Connect the ring to measure.").font(.caption).foregroundStyle(.secondary) }
            else if ring.charging { Text("It is charging: put it on to measure.").font(.caption).foregroundStyle(.secondary) }
            if let e = ring.measureError { Label(e, systemImage: "exclamationmark.triangle").font(.caption).foregroundStyle(.orange) }
        }
    }
}

/// Una linea por dia, no una por medicion.
private struct HistoryList: View {
    let metric: Metric
    @EnvironmentObject private var health: HealthStore

    private var rows: [(day: Date, value: String, detail: String)] {
        switch metric {
        case .steps: return health.days.reversed().map { ($0.day, String(localized: "\($0.steps.formatted()) steps"), "\(km(health.profile.meters($0.steps))) · \(health.profile.kcal($0.steps)) kcal") }
        case .sleep:
            return Set((health.nights + health.naps).map(\.day)).sorted(by: >).map { day in
                let night = health.nights.first { $0.day == day }
                let times = night.map { "\($0.start.formatted(.dateTime.hour().minute())) – \($0.end.formatted(.dateTime.hour().minute()))" }
                return (day, night.map { hours($0.asleep) } ?? "—", [times, health.nap(on: day).map(napText)].compactMap { $0 }.joined(separator: "\n"))
            }
        default:
            return Dictionary(grouping: metric.kind.map { health.of($0) } ?? []) { Calendar.current.startOfDay(for: $0.date) }
                .sorted { $0.key > $1.key }.map { day, r in
                    let v = r.map(\.value)
                    return (day, "\(Int((Double(v.reduce(0, +)) / Double(v.count)).rounded())) \(metric.unit)", "\(v.min()!)–\(v.max()!) · " + String(localized: "\(v.count) readings"))
                }
        }
    }

    var body: some View {
        List(rows, id: \.day) { r in
            HStack {
                VStack(alignment: .leading, spacing: 2) {
                    Text(r.day, format: .dateTime.weekday(.wide).day().month())
                    Text(r.detail).font(.caption).foregroundStyle(.secondary)
                }
                Spacer()
                Text(r.value).font(.headline.monospacedDigit())
            }
        }
        .overlay { if rows.isEmpty { ContentUnavailableView("No data yet", systemImage: metric.icon) } }
        .navigationTitle(metric.title).navigationBarTitleDisplayMode(.inline)
    }
}
