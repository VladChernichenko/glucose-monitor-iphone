import SwiftUI
import PDFKit
import UIKit

// MARK: - Numbers

/// The numbers behind the doctor report, from the sensor history and the logged notes. Pure, so it is
/// unit-tested. Glucose in mmol/L; the PDF converts for display. Ranges are the international consensus
/// ones (3.9-10.0 in range), not the user's own target.
struct DoctorReportStats {
    static let veryLow = 3.0, low = 3.9, high = 10.0, veryHigh = 13.9
    /// A reading covers this long at most; a longer gap is missing data.
    static let maxGap: TimeInterval = 20 * 60
    /// A low counts as an event once it lasts this long.
    static let eventMinutes: TimeInterval = 15 * 60
    static let binMinutes = 30

    struct Episode: Equatable { let start: Date; let end: Date }

    struct Bin: Equatable {
        let p10, p25, p50, p75, p90: Double
    }

    struct Day: Equatable {
        let day: Date
        let meanMmol: Double?
        let inRangePct: Double?
        let lows: Int
        let carbsG: Double
        let rapidU: Double
        let basalU: Double
    }

    let from: Date
    let to: Date
    let readings: Int
    let coveragePct: Double
    let meanMmol: Double?
    let sdMmol: Double?
    let cvPct: Double?
    /// Glucose management indicator [%], from the mean.
    let gmiPct: Double?
    let veryLowPct, lowPct, inRangePct, highPct, veryHighPct: Double
    let lowEpisodes: [Episode]
    let veryLowEpisodes: [Episode]
    /// Percentiles by time of day, one per `binMinutes`; nil where there are too few readings.
    let profile: [Bin?]
    let daily: [Day]

    var days: Int { max(1, Int((to.timeIntervalSince(from) / 86_400).rounded())) }
    var hasData: Bool { readings > 0 }
    /// The consensus asks for at least 70% of the period; below it the numbers say less.
    static let minCoveragePct = 70.0
    var coverageIsLow: Bool { hasData && coveragePct < Self.minCoveragePct }

    static func compute(points: [GlucoseChartPoint], notes: [BackendAPI.GlucoseNote],
                        from: Date, to: Date, calendar: Calendar = .current) -> DoctorReportStats {
        let pts = points.filter { $0.time >= from && $0.time < to }.sorted { $0.time < $1.time }
        let values = pts.map(\.mmol)
        let n = Double(values.count)
        let mean = values.isEmpty ? nil : values.reduce(0, +) / n
        let sd: Double? = mean.flatMap { m in
            values.count > 1 ? (values.map { ($0 - m) * ($0 - m) }.reduce(0, +) / (n - 1)).squareRoot() : nil
        }
        func share(_ test: (Double) -> Bool) -> Double {
            values.isEmpty ? 0 : Double(values.filter(test).count) / n * 100
        }
        var covered: TimeInterval = 0
        for (a, b) in zip(pts, pts.dropFirst()) { covered += min(b.time.timeIntervalSince(a.time), maxGap) }
        if !pts.isEmpty { covered += 5 * 60 }
        let lowEv = episodes(pts, below: low)
        let vlowEv = episodes(pts, below: veryLow)
        return DoctorReportStats(
            from: from, to: to, readings: values.count,
            coveragePct: min(100, covered / max(1, to.timeIntervalSince(from)) * 100),
            meanMmol: mean, sdMmol: sd,
            cvPct: mean.flatMap { m in sd.map { $0 / m * 100 } },
            gmiPct: mean.map { 3.31 + 0.02392 * GlucoseUnit.mmolToMgdl($0) },
            veryLowPct: share { $0 < veryLow },
            lowPct: share { $0 >= veryLow && $0 < low },
            inRangePct: share { $0 >= low && $0 <= high },
            highPct: share { $0 > high && $0 <= veryHigh },
            veryHighPct: share { $0 > veryHigh },
            lowEpisodes: lowEv, veryLowEpisodes: vlowEv,
            profile: profile(pts, calendar: calendar),
            daily: daily(pts, notes: notes, lowEpisodes: lowEv, from: from, to: to, calendar: calendar))
    }

    /// Runs of readings below `limit` that last at least 15 minutes; a gap over 20 minutes ends a run.
    static func episodes(_ pts: [GlucoseChartPoint], below limit: Double) -> [Episode] {
        var out: [Episode] = []
        var start: Date?, last: Date?
        func close() {
            if let s = start, let l = last, l.timeIntervalSince(s) >= eventMinutes { out.append(Episode(start: s, end: l)) }
            start = nil; last = nil
        }
        for p in pts {
            if p.mmol < limit {
                if let l = last, p.time.timeIntervalSince(l) > maxGap { close() }
                if start == nil { start = p.time }
                last = p.time
            } else {
                close()
            }
        }
        close()
        return out
    }

    static func percentile(_ sorted: [Double], _ q: Double) -> Double {
        guard sorted.count > 1 else { return sorted.first ?? 0 }
        let pos = q * Double(sorted.count - 1)
        let lo = Int(pos.rounded(.down)), hi = min(sorted.count - 1, lo + 1)
        return sorted[lo] + (sorted[hi] - sorted[lo]) * (pos - Double(lo))
    }

    private static func profile(_ pts: [GlucoseChartPoint], calendar: Calendar) -> [Bin?] {
        var bins = [[Double]](repeating: [], count: 24 * 60 / binMinutes)
        for p in pts {
            let c = calendar.dateComponents([.hour, .minute], from: p.time)
            bins[((c.hour ?? 0) * 60 + (c.minute ?? 0)) / binMinutes].append(p.mmol)
        }
        return bins.map { v in
            guard v.count >= 5 else { return nil }
            let s = v.sorted()
            return Bin(p10: percentile(s, 0.10), p25: percentile(s, 0.25), p50: percentile(s, 0.5),
                       p75: percentile(s, 0.75), p90: percentile(s, 0.90))
        }
    }

    private static func daily(_ pts: [GlucoseChartPoint], notes: [BackendAPI.GlucoseNote],
                              lowEpisodes: [Episode], from: Date, to: Date, calendar: Calendar) -> [Day] {
        var out: [Day] = []
        var day = calendar.startOfDay(for: from)
        while day < to {
            let next = calendar.date(byAdding: .day, value: 1, to: day) ?? day.addingTimeInterval(86_400)
            let v = pts.filter { $0.time >= day && $0.time < next }.map(\.mmol)
            let dayNotes = notes.filter { n in n.timestamp.map { $0 >= day && $0 < next } ?? false }
            let food = dayNotes.filter { !$0.isActivity && !$0.isLongActing }
            out.append(Day(
                day: day,
                meanMmol: v.isEmpty ? nil : v.reduce(0, +) / Double(v.count),
                inRangePct: v.isEmpty ? nil : Double(v.filter { $0 >= low && $0 <= high }.count) / Double(v.count) * 100,
                lows: lowEpisodes.filter { $0.start >= day && $0.start < next }.count,
                carbsG: food.reduce(0) { $0 + $1.carbs },
                rapidU: food.reduce(0) { $0 + $1.insulin },
                basalU: dayNotes.filter(\.isLongActing).reduce(0) { $0 + $1.insulin }))
            day = next
        }
        return out
    }
}

// MARK: - PDF

/// Draws the report on A4 pages: a summary page and a day-by-day log. Print-friendly (white, dark text).
enum DoctorReportPDF {
    private static let page = CGRect(x: 0, y: 0, width: 595, height: 842)
    private static let margin: CGFloat = 40
    private static var width: CGFloat { page.width - 2 * margin }

    private static let cVeryLow = UIColor(red: 0.55, green: 0.10, blue: 0.10, alpha: 1)
    private static let cLow = UIColor(red: 0.85, green: 0.33, blue: 0.31, alpha: 1)
    private static let cInRange = UIColor(red: 0.23, green: 0.65, blue: 0.36, alpha: 1)
    private static let cHigh = UIColor(red: 0.94, green: 0.68, blue: 0.31, alpha: 1)
    private static let cVeryHigh = UIColor(red: 0.91, green: 0.45, blue: 0.17, alpha: 1)
    private static let grey = UIColor(white: 0.45, alpha: 1)

    static func render(_ s: DoctorReportStats, unit: String) -> Data {
        let mgdl = GlucoseUnit.isMgdl(unit)
        func g(_ mmol: Double) -> String { mgdl ? String(format: "%.0f", mmol * GlucoseUnit.mgdlPerMmol) : String(format: "%.1f", mmol) }
        let label = mgdl ? "mg/dL" : "mmol/L"
        let renderer = UIGraphicsPDFRenderer(bounds: page, format: {
            let f = UIGraphicsPDFRendererFormat()
            f.documentInfo = [kCGPDFContextTitle as String: "Glucose report"]
            return f
        }())
        return renderer.pdfData { ctx in
            ctx.beginPage()
            summary(s, g: g, label: label, mgdl: mgdl)
            ctx.beginPage()
            dailyLog(s, g: g, label: label)
        }
    }

    private static func dateRange(_ s: DoctorReportStats) -> String {
        let f = DateFormatter(); f.dateFormat = "d MMM yyyy"
        let last = s.to.addingTimeInterval(-1)
        return "\(f.string(from: s.from)) – \(f.string(from: last))  (\(s.days) days)"
    }

    private static func text(_ s: String, _ x: CGFloat, _ y: CGFloat, size: CGFloat = 10, bold: Bool = false,
                             color: UIColor = .black, width w: CGFloat = 300, align: NSTextAlignment = .left) {
        let style = NSMutableParagraphStyle(); style.alignment = align
        (s as NSString).draw(in: CGRect(x: x, y: y, width: w, height: size * 1.5),
                             withAttributes: [.font: UIFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular),
                                              .foregroundColor: color, .paragraphStyle: style])
    }

    private static func summary(_ s: DoctorReportStats, g: (Double) -> String, label: String, mgdl: Bool) {
        text("Glucose report", margin, 40, size: 24, bold: true)
        text(dateRange(s), margin, 72, size: 12, color: grey)
        text("Sensor data coverage \(Int(s.coveragePct.rounded()))%", margin, 72, size: 12,
             color: s.coverageIsLow ? cVeryHigh : grey, width: width, align: .right)

        // Key numbers.
        let cells: [(String, String, String)] = [
            ("Average glucose", s.meanMmol.map(g) ?? "–", label),
            ("GMI (estimated A1c)", s.gmiPct.map { String(format: "%.1f", $0) } ?? "–", "%"),
            ("Variability (SD)", s.sdMmol.map(g) ?? "–", label),
            ("Variability (CV)", s.cvPct.map { String(format: "%.0f", $0) } ?? "–", "%  (target ≤ 36)")]
        let cw = width / 4
        for (i, c) in cells.enumerated() {
            let x = margin + CGFloat(i) * cw
            text(c.0, x, 104, size: 9, color: grey, width: cw - 6)
            text(c.1, x, 118, size: 22, bold: true, width: cw - 6)
            text(c.2, x, 146, size: 9, color: grey, width: cw - 6)
        }

        // Time in ranges.
        text("Time in ranges", margin, 176, size: 13, bold: true)
        let bands: [(String, Double, UIColor)] = [
            ("Very high  > \(g(DoctorReportStats.veryHigh))", s.veryHighPct, cVeryHigh),
            ("High  \(g(DoctorReportStats.high + 0.1))–\(g(DoctorReportStats.veryHigh))", s.highPct, cHigh),
            ("In range  \(g(DoctorReportStats.low))–\(g(DoctorReportStats.high))", s.inRangePct, cInRange),
            ("Low  \(g(DoctorReportStats.veryLow))–\(g(DoctorReportStats.low - 0.1))", s.lowPct, cLow),
            ("Very low  < \(g(DoctorReportStats.veryLow))", s.veryLowPct, cVeryLow)]
        var x = margin
        for b in bands.reversed() {
            let w = width * CGFloat(b.1 / 100)
            b.2.setFill(); UIRectFill(CGRect(x: x, y: 198, width: w, height: 22)); x += w
        }
        for (i, b) in bands.enumerated() {
            let y = 232 + CGFloat(i) * 16
            b.2.setFill(); UIRectFill(CGRect(x: margin, y: y + 2, width: 9, height: 9))
            text(b.0, margin + 16, y, size: 10, width: 260)
            text(String(format: "%.0f%%", b.1), margin + 260, y, size: 10, bold: true, width: 50, align: .right)
        }
        text("Low events (15 min or more)", margin + 340, 232, size: 10, bold: true, width: 175)
        text("Below \(g(DoctorReportStats.low)): \(s.lowEpisodes.count)", margin + 340, 248, size: 10, width: 175)
        text("Below \(g(DoctorReportStats.veryLow)): \(s.veryLowEpisodes.count)", margin + 340, 264, size: 10, width: 175)

        // Daily profile.
        text("Typical day (median and spread by time of day)", margin, 330, size: 13, bold: true)
        profileChart(s, rect: CGRect(x: margin + 34, y: 356, width: width - 34, height: 280), mgdl: mgdl)

        if s.coverageIsLow {
            text("Sensor data covers less than \(Int(DoctorReportStats.minCoveragePct))% of this period, so the averages and "
                 + "ranges above may not represent a typical day.", margin, 736, size: 9, bold: true, color: cVeryHigh, width: width)
        }
        let foot = "Ranges follow the international consensus on CGM metrics. GMI is estimated from the average glucose. "
            + "Prepared from sensor data and entries in the Glucose Monitor app; informational only, not a diagnosis."
        (foot as NSString).draw(in: CGRect(x: margin, y: 770, width: width, height: 40),
                                withAttributes: [.font: UIFont.systemFont(ofSize: 8), .foregroundColor: grey])
    }

    private static func profileChart(_ s: DoctorReportStats, rect: CGRect, mgdl: Bool) {
        let top = max(14.0, (s.profile.compactMap { $0?.p90 }.max() ?? 14).rounded(.up) + 1)
        func y(_ v: Double) -> CGFloat { rect.maxY - CGFloat(min(v, top) / top) * rect.height }
        let n = s.profile.count
        func x(_ i: Int) -> CGFloat { rect.minX + (CGFloat(i) + 0.5) / CGFloat(n) * rect.width }

        UIColor(red: 0.23, green: 0.65, blue: 0.36, alpha: 0.12).setFill()
        UIRectFill(CGRect(x: rect.minX, y: y(DoctorReportStats.high), width: rect.width,
                          height: y(DoctorReportStats.low) - y(DoctorReportStats.high)))
        UIColor(white: 0.8, alpha: 1).setStroke()
        UIBezierPath(rect: rect).stroke()
        for (v, name) in [(DoctorReportStats.low, 3.9), (DoctorReportStats.high, 10.0), (DoctorReportStats.veryHigh, 13.9)] {
            let line = UIBezierPath(); line.move(to: CGPoint(x: rect.minX, y: y(v))); line.addLine(to: CGPoint(x: rect.maxX, y: y(v)))
            line.lineWidth = 0.5; line.setLineDash([3, 3], count: 2, phase: 0)
            (v == DoctorReportStats.veryHigh ? UIColor(white: 0.8, alpha: 1) : cInRange).setStroke(); line.stroke()
            text(mgdl ? String(format: "%.0f", name * GlucoseUnit.mgdlPerMmol) : String(format: "%.1f", name),
                 rect.minX - 34, y(v) - 6, size: 8, color: grey, width: 30, align: .right)
        }
        for h in stride(from: 0, through: 24, by: 6) {
            let gx = rect.minX + CGFloat(h) / 24 * rect.width
            text(String(format: "%02d:00", h % 24 == 0 && h > 0 ? 24 : h), gx - 20, rect.maxY + 4, size: 8,
                 color: grey, width: 40, align: .center)
        }

        // Runs of bins with data, so a gap is not bridged.
        var runs: [[Int]] = [[]]
        for i in 0..<n { if s.profile[i] != nil { runs[runs.count - 1].append(i) } else if !runs[runs.count - 1].isEmpty { runs.append([]) } }
        for run in runs where run.count > 1 {
            func band(_ lo: KeyPath<DoctorReportStats.Bin, Double>, _ hi: KeyPath<DoctorReportStats.Bin, Double>, _ c: UIColor) {
                let path = UIBezierPath()
                path.move(to: CGPoint(x: x(run[0]), y: y(s.profile[run[0]]![keyPath: hi])))
                for i in run.dropFirst() { path.addLine(to: CGPoint(x: x(i), y: y(s.profile[i]![keyPath: hi]))) }
                for i in run.reversed() { path.addLine(to: CGPoint(x: x(i), y: y(s.profile[i]![keyPath: lo]))) }
                path.close(); c.setFill(); path.fill()
            }
            band(\.p10, \.p90, UIColor(red: 0.27, green: 0.55, blue: 0.80, alpha: 0.20))
            band(\.p25, \.p75, UIColor(red: 0.27, green: 0.55, blue: 0.80, alpha: 0.35))
            let med = UIBezierPath()
            med.move(to: CGPoint(x: x(run[0]), y: y(s.profile[run[0]]!.p50)))
            for i in run.dropFirst() { med.addLine(to: CGPoint(x: x(i), y: y(s.profile[i]!.p50))) }
            med.lineWidth = 2; UIColor(red: 0.10, green: 0.30, blue: 0.60, alpha: 1).setStroke(); med.stroke()
        }
        text("Median   ·   darker band: 25–75%   ·   lighter band: 10–90% of readings", rect.minX, rect.maxY + 20,
             size: 8, color: grey, width: rect.width)
    }

    private static func dailyLog(_ s: DoctorReportStats, g: (Double) -> String, label: String) {
        text("Day by day", margin, 40, size: 20, bold: true)
        text("Glucose in \(label). Carbs and insulin are what was logged in the app.", margin, 68, size: 10, color: grey, width: width)
        let cols: [(String, CGFloat, NSTextAlignment)] = [
            ("Date", 0, .left), ("Average", 120, .right), ("In range", 185, .right), ("Lows", 250, .right),
            ("Carbs, g", 320, .right), ("Rapid, U", 390, .right), ("Basal, U", 460, .right)]
        let f = DateFormatter(); f.dateFormat = "EEE d MMM"
        func row(_ cells: [String], y: CGFloat, bold: Bool, color: UIColor = .black) {
            for (c, spec) in zip(cells, cols) {
                text(c, margin + spec.1, y, size: 10, bold: bold, color: color, width: spec.0 == "Date" ? 120 : 55, align: spec.2)
            }
        }
        row(cols.map(\.0), y: 96, bold: true, color: grey)
        UIColor(white: 0.8, alpha: 1).setFill(); UIRectFill(CGRect(x: margin, y: 112, width: width, height: 0.5))
        let rowH: CGFloat = 20
        for (i, d) in s.daily.enumerated() {
            let y = 118 + CGFloat(i) * rowH
            if i % 2 == 1 { UIColor(white: 0.96, alpha: 1).setFill(); UIRectFill(CGRect(x: margin, y: y - 3, width: width, height: rowH)) }
            row([f.string(from: d.day),
                 d.meanMmol.map(g) ?? "–",
                 d.inRangePct.map { String(format: "%.0f%%", $0) } ?? "–",
                 d.lows > 0 ? "\(d.lows)" : "–",
                 d.carbsG > 0 ? String(format: "%.0f", d.carbsG) : "–",
                 d.rapidU > 0 ? String(format: "%.1f", d.rapidU) : "–",
                 d.basalU > 0 ? String(format: "%.1f", d.basalU) : "–"], y: y, bold: false)
        }
    }
}

// MARK: - Screen

private struct PDFPreview: UIViewRepresentable {
    let data: Data
    func makeUIView(context: Context) -> PDFView {
        let v = PDFView()
        v.autoScales = true
        v.displayMode = .singlePageContinuous
        v.backgroundColor = .clear
        return v
    }
    func updateUIView(_ v: PDFView, context: Context) { v.document = PDFDocument(data: data) }
}

/// Settings > Reports: builds a PDF for the last two or four weeks, shows it, and shares it.
struct DoctorReportView: View {
    @EnvironmentObject var appState: AppState
    @State private var days = 14
    @State private var phase: Phase = .loading

    private enum Phase { case loading, ready(DoctorReportStats, Data, URL), failed(String) }

    var body: some View {
        VStack(spacing: 14) {
            Picker("Period", selection: $days) {
                Text("2 weeks").tag(14)
                Text("4 weeks").tag(28)
            }
            .pickerStyle(.segmented)

            switch phase {
            case .loading:
                ProgressView().frame(maxWidth: .infinity, maxHeight: .infinity)
            case .failed(let message):
                Text(message).font(.subheadline).foregroundStyle(.secondary)
                    .multilineTextAlignment(.center).frame(maxWidth: .infinity, maxHeight: .infinity)
            case .ready(let stats, let data, let url):
                if stats.hasData {
                    if stats.coverageIsLow {
                        Text("Sensor data covers \(Int(stats.coveragePct.rounded()))% of this period; the report says so.")
                            .font(.footnote).foregroundStyle(.orange).multilineTextAlignment(.center)
                    }
                    PDFPreview(data: data)
                        .clipShape(RoundedRectangle(cornerRadius: 12))
                    ShareLink(item: url) {
                        Label("Share PDF", systemImage: "square.and.arrow.up").frame(maxWidth: .infinity)
                    }
                    .buttonStyle(CardButtonStyle(isPrimary: true, expands: true))
                } else {
                    Text("No sensor readings in this period yet.").font(.subheadline).foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, maxHeight: .infinity)
                }
            }
        }
        .padding()
        .background(DashboardTheme.background.ignoresSafeArea())
        .navigationTitle("Doctor report")
        .navigationBarTitleDisplayMode(.inline)
        .task(id: days) { await build() }
    }

    private func build() async {
        phase = .loading
        let to = Date()
        let from = Calendar.current.date(byAdding: .day, value: -days, to: to) ?? to.addingTimeInterval(-Double(days) * 86_400)
        do {
            async let entries: [BackendAPI.NightscoutEntry] = appState.dataSource == "nightscout"
                ? BackendAPI.fetchNightscoutEntriesWithFallbacks(count: days * 300)
                : BackendAPI.fetchNightscoutChartData(count: days * 300, since: from)
            async let notes = BackendAPI.fetchNotes()
            let points = AppState.nightscoutEntriesToChartPoints(try await entries)
            let stats = DoctorReportStats.compute(points: points, notes: try await notes, from: from, to: to)
            let data = DoctorReportPDF.render(stats, unit: appState.preferredGlucoseUnit)
            let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
            let url = FileManager.default.temporaryDirectory
                .appendingPathComponent("Glucose-report-\(f.string(from: from))-\(f.string(from: to)).pdf")
            try data.write(to: url, options: .atomic)
            phase = .ready(stats, data, url)
        } catch is CancellationError {
            return
        } catch {
            phase = .failed("Could not load the data. Check the connection and try again.")
        }
    }
}
