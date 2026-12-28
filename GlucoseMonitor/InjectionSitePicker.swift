import SwiftUI

/// A body zone for insulin injections (spec F7). Geometry is in a 120 x 250 body space that matches
/// `BodySilhouette`. Left/right are the user's own sides: on the front view their right side is on the left of the picture.
struct InjectionZone: Identifiable, Equatable {
    enum View { case front, back }

    let code: String
    let label: String
    let view: View
    let rect: CGRect

    var id: String { code }

    static let unknown = "unknown"

    static let all: [InjectionZone] = [
        .init(code: "abd_ur", label: "Belly, upper right", view: .front, rect: CGRect(x: 44, y: 87, width: 15, height: 18)),
        .init(code: "abd_ul", label: "Belly, upper left", view: .front, rect: CGRect(x: 61, y: 87, width: 15, height: 18)),
        .init(code: "abd_lr", label: "Belly, lower right", view: .front, rect: CGRect(x: 44, y: 107, width: 15, height: 18)),
        .init(code: "abd_ll", label: "Belly, lower left", view: .front, rect: CGRect(x: 61, y: 107, width: 15, height: 18)),
        .init(code: "thigh_r", label: "Thigh, right front", view: .front, rect: CGRect(x: 41, y: 142, width: 16, height: 40)),
        .init(code: "thigh_l", label: "Thigh, left front", view: .front, rect: CGRect(x: 63, y: 142, width: 16, height: 40)),
        .init(code: "arm_l", label: "Arm, left (back)", view: .back, rect: CGRect(x: 23.5, y: 57, width: 11, height: 32)),
        .init(code: "arm_r", label: "Arm, right (back)", view: .back, rect: CGRect(x: 85.5, y: 57, width: 11, height: 32)),
        .init(code: "flank_l", label: "Flank, left", view: .back, rect: CGRect(x: 44, y: 93, width: 13, height: 18)),
        .init(code: "flank_r", label: "Flank, right", view: .back, rect: CGRect(x: 63, y: 93, width: 13, height: 18)),
        .init(code: "butt_l", label: "Buttock, left upper-outer", view: .back, rect: CGRect(x: 42, y: 117, width: 16, height: 17)),
        .init(code: "butt_r", label: "Buttock, right upper-outer", view: .back, rect: CGRect(x: 62, y: 117, width: 16, height: 17)),
    ]

    static func label(for code: String?) -> String? {
        guard let code else { return nil }
        if code == unknown { return "Not remembered" }
        return all.first { $0.code == code }?.label
    }
}

/// Pure rotation helpers for the picker (unit tested).
enum InjectionSiteRules {
    static let repeatLimit = 3

    /// Picking `zone` makes it the same body zone `repeatLimit` times in a row. `recent` is newest first;
    /// "unknown" answers and the dose being answered are skipped.
    static func wouldRepeat(_ zone: String, recent: [BackendAPI.InjectionSites.Recent], excluding noteId: String) -> Bool {
        let previous = recent.filter { $0.noteId != noteId && $0.zone != InjectionZone.unknown }.prefix(repeatLimit - 1)
        return previous.count == repeatLimit - 1 && previous.allSatisfy { $0.zone == zone }
    }

    /// The server colours and reports the last 30 days only, so no date means "not in that window".
    static func usageLine(lastUsedAt: Date?, now: Date) -> String {
        guard let lastUsedAt else { return "Not used in the last 30 days." }
        let hours = Int(now.timeIntervalSince(lastUsedAt) / 3600)
        if hours < 1 { return "Used less than an hour ago." }
        if hours < 24 { return "Last used \(hours) h ago." }
        let days = hours / 24
        return "Last used \(days) \(days == 1 ? "day" : "days") ago."
    }
}

/// "Where did you inject?" after an insulin dose: a front/back body map coloured by recent use, with
/// the suggested next zone outlined. Saving stores the zone on the dose's note.
struct InjectionSitePickerSheet: View {
    @EnvironmentObject private var appState: AppState
    @Environment(\.dismiss) private var dismiss

    let note: BackendAPI.GlucoseNote
    /// Pushed inside another navigation stack (the note editor) instead of shown as its own sheet.
    var embedded = false

    @State private var sites: BackendAPI.InjectionSites?
    @State private var selected: String?
    @State private var saving = false
    @State private var failed = false

    private var doseLine: String {
        let units = note.insulin.rounded() == note.insulin ? String(Int(note.insulin)) : String(format: "%.1f", note.insulin)
        let kind = note.isLongActing ? note.meal : "Rapid Insulin"
        let time = note.timestamp.map { " \u{2022} \($0.formatted(date: .omitted, time: .shortened))" } ?? ""
        return "\(units) U \(kind)\(time)"
    }

    var body: some View {
        if embedded {
            content
        } else {
            NavigationStack { content }
        }
    }

    private var content: some View {
        Group {
            ScrollView {
                VStack(spacing: 14) {
                    Label(doseLine, systemImage: "syringe.fill")
                        .font(.subheadline.weight(.medium))
                        .padding(.horizontal, 14)
                        .padding(.vertical, 8)
                        .background(DashboardTheme.card, in: RoundedRectangle(cornerRadius: 10))
                        .overlay(RoundedRectangle(cornerRadius: 10).stroke(DashboardTheme.border))

                    if let warning = sites?.warning {
                        warningLine(warning.message)
                    }

                    HStack(alignment: .top, spacing: 12) {
                        figure(.front, title: "Front")
                        figure(.back, title: "Back")
                    }

                    zoneCard

                    if failed {
                        Text("Couldn't save the site. Try again.").font(.footnote).foregroundStyle(.red)
                    }

                    Button {
                        if let selected { Task { await save(selected) } }
                    } label: {
                        Text("Save Site")
                            .font(.body.weight(.semibold))
                            .frame(maxWidth: .infinity, minHeight: 52)
                            .foregroundStyle(canSave ? Color.black : Color.secondary)
                            .background(canSave ? DashboardTheme.line : Color.secondary.opacity(0.18),
                                        in: RoundedRectangle(cornerRadius: 12))
                    }
                    .buttonStyle(.plain)
                    .disabled(!canSave)

                    Button("Don't remember") { Task { await save(InjectionZone.unknown) } }
                        .frame(minHeight: 36)
                        .disabled(saving)
                }
                .padding()
            }
            .background(DashboardTheme.background.ignoresSafeArea())
            .tint(DashboardTheme.line)
            .navigationTitle("Where did you inject?")
            .navigationBarTitleDisplayMode(.inline)
            .toolbar {
                if !embedded {
                    ToolbarItem(placement: .confirmationAction) { Button("Skip") { dismiss() } }
                }
            }
            .onAppear {
                // Show where this dose already went; saving again just confirms or changes it.
                if selected == nil, let zone = note.siteZone, zone != InjectionZone.unknown { selected = zone }
            }
            .task { sites = try? await BackendAPI.fetchInjectionSites(rapid: !note.isLongActing) }
        }
    }

    private var canSave: Bool { selected != nil && !saving }

    private func figure(_ view: InjectionZone.View, title: String) -> some View {
        VStack(spacing: 4) {
            BodyMapView(view: view, sites: sites, selected: selected) { selected = $0 }
            Text(title.uppercased()).font(.caption).foregroundStyle(.secondary)
        }
        .frame(maxWidth: .infinity)
    }

    /// The tapped zone, or the suggested one before a tap. Saving still needs a tap: a preselected
    /// suggestion would be stored as the real site by anyone who just presses Save.
    private var zoneCard: some View {
        let code = selected ?? sites?.suggested
        let zone = sites?.zones.first { $0.zone == code }
        let isFree = zone.map { $0.status == "FREE" } ?? true
        return VStack(alignment: .leading, spacing: 10) {
            Label(InjectionZone.label(for: code) ?? "Tap where you injected", systemImage: "target")
                .font(.headline)
                .foregroundStyle(DashboardTheme.line)

            if sites != nil, code != nil {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Image(systemName: isFree ? "checkmark" : "exclamationmark.triangle.fill")
                        .foregroundStyle(isFree ? DashboardTheme.good : Color.orange)
                    Text(usageText(code: code, lastUsedAt: zone?.lastUsedAt))
                        .foregroundStyle(.secondary)
                }
                .font(.footnote)
            }

            if let selected, InjectionSiteRules.wouldRepeat(selected, recent: sites?.recent ?? [], excluding: note.id) {
                warningLine("Rotate: this would be the same spot \(InjectionSiteRules.repeatLimit) times in a row. Repeated use causes lumps that absorb insulin unpredictably.")
            }

            Divider()
            legend
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(14)
        .background(DashboardTheme.card, in: RoundedRectangle(cornerRadius: 14))
        .overlay(RoundedRectangle(cornerRadius: 14).stroke(DashboardTheme.border))
    }

    private func usageText(code: String?, lastUsedAt: Date?) -> String {
        let line = InjectionSiteRules.usageLine(lastUsedAt: lastUsedAt, now: Date())
        guard code == sites?.suggested else { return line }
        return "Recommended zone. \(line) Rotating sites helps prevent lumps."
    }

    private func warningLine(_ text: String) -> some View {
        Label(text, systemImage: "exclamationmark.triangle.fill")
            .font(.footnote)
            .foregroundStyle(.orange)
    }

    private var legend: some View {
        HStack(spacing: 14) {
            legendItem(BodyMapView.recentColor, "Used < 24 h")
            legendItem(BodyMapView.warmColor, "24\u{2013}72 h")
            HStack(spacing: 4) {
                RoundedRectangle(cornerRadius: 3)
                    .strokeBorder(DashboardTheme.line, style: StrokeStyle(lineWidth: 1.5, dash: [3, 2]))
                    .frame(width: 13, height: 13)
                Text("Suggested")
            }
        }
        .font(.caption)
        .foregroundStyle(.secondary)
    }

    private func legendItem(_ color: Color, _ text: String) -> some View {
        HStack(spacing: 4) {
            RoundedRectangle(cornerRadius: 3).fill(color.opacity(0.45))
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(color))
                .frame(width: 13, height: 13)
            Text(text)
        }
    }

    private func save(_ zone: String) async {
        saving = true
        failed = false
        defer { saving = false }
        if await appState.recordInjectionSite(noteId: note.id, zone: zone) {
            dismiss()
        } else {
            failed = true
        }
    }
}

/// One body view (front or back) with tappable zones.
struct BodyMapView: View {
    static let recentColor = Color(red: 0.96, green: 0.36, blue: 0.38)
    static let warmColor = Color.orange
    private static let space = CGSize(width: 120, height: 250)

    let view: InjectionZone.View
    let sites: BackendAPI.InjectionSites?
    let selected: String?
    let onPick: (String) -> Void

    var body: some View {
        GeometryReader { geo in
            let s = geo.size.width / Self.space.width
            ZStack(alignment: .topLeading) {
                BodySilhouette().fill(Color.secondary.opacity(0.28))
                BodySilhouette().stroke(Color.secondary.opacity(0.65), lineWidth: 1)
                // The head is drawn over the neck, opaque so the neck's closing line stays hidden.
                BodyHead().fill(DashboardTheme.background)
                BodyHead().fill(Color.secondary.opacity(0.28))
                BodyHead().stroke(Color.secondary.opacity(0.65), lineWidth: 1)
                BodyDetails(view: view).stroke(Color.secondary.opacity(0.45), lineWidth: 1)
                ForEach(InjectionZone.all.filter { $0.view == view }) { zone in
                    zoneShape(zone, scale: s)
                }
                sideLabels(scale: s)
            }
        }
        .aspectRatio(Self.space.width / Self.space.height, contentMode: .fit)
        .frame(maxWidth: 158)
    }

    private func zoneShape(_ zone: InjectionZone, scale s: CGFloat) -> some View {
        let isSelected = selected == zone.code
        let isSuggested = sites?.suggested == zone.code
        let color = statusColor(for: zone.code)
        let shape = ZoneShape(code: zone.code, scale: s)
        let width = zone.rect.width * s, height = zone.rect.height * s
        return shape
            .fill(isSelected ? DashboardTheme.line : color.opacity(color == DashboardTheme.line ? 0.2 : 0.45))
            .overlay(shape.stroke(isSelected ? DashboardTheme.line : color, lineWidth: 1.3))
            .frame(width: width, height: height)
            .shadow(color: isSelected || (selected == nil && isSuggested) ? DashboardTheme.line.opacity(0.9) : .clear, radius: 7)
            .overlay {
                if isSuggested {
                    RoundedRectangle(cornerRadius: 7 * s)
                        .strokeBorder(DashboardTheme.line, style: StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .frame(width: width + 9, height: height + 9)
                }
            }
            // A little larger than the drawn zone, so the narrow arm zones are easy to hit.
            .contentShape(Rectangle().inset(by: -3))
            .onTapGesture { onPick(zone.code) }
            .rotationEffect(.degrees(zone.code == "arm_l" ? 13 : zone.code == "arm_r" ? -13 : 0))
            .position(x: zone.rect.midX * s, y: zone.rect.midY * s)
            .accessibilityElement()
            .accessibilityLabel(zone.label)
            .accessibilityValue(accessibilityStatus(zone.code))
            .accessibilityAddTraits(isSelected ? [.isButton, .isSelected] : .isButton)
    }

    private func statusColor(for code: String) -> Color {
        switch sites?.zones.first(where: { $0.zone == code })?.status {
        case "USED_24H": return Self.recentColor
        case "USED_72H": return Self.warmColor
        default: return DashboardTheme.line
        }
    }

    private func accessibilityStatus(_ code: String) -> String {
        switch sites?.zones.first(where: { $0.zone == code })?.status {
        case "USED_24H": return "used in the last 24 hours"
        case "USED_72H": return "used in the last 3 days"
        default: return sites?.suggested == code ? "suggested" : ""
        }
    }

    private func sideLabels(scale s: CGFloat) -> some View {
        // Front: the user's right side is on the picture's left; back: their left is on the left.
        let left = view == .front ? "R" : "L", right = view == .front ? "L" : "R"
        return ZStack {
            Text(left).position(x: 12 * s, y: 240 * s)
            Text(right).position(x: 108 * s, y: 240 * s)
        }
        .font(.caption2)
        .foregroundStyle(.secondary)
        .allowsHitTesting(false)
    }
}

/// A zone outline: rounded, with the belly quarters rounder on their outer corner so the four read as
/// one circle, the arms as capsules and the thighs narrowing towards the knee.
private struct ZoneShape: Shape {
    let code: String
    let scale: CGFloat

    func path(in rect: CGRect) -> Path {
        if code.hasPrefix("arm") { return Capsule().path(in: rect) }
        let small = 3 * scale, large = 11 * scale
        if code.hasPrefix("thigh") {
            let taper = rect.width * 0.14
            var path = Path()
            path.move(to: CGPoint(x: rect.minX, y: rect.minY + large / 2))
            path.addQuadCurve(to: CGPoint(x: rect.midX, y: rect.minY), control: CGPoint(x: rect.minX, y: rect.minY))
            path.addQuadCurve(to: CGPoint(x: rect.maxX, y: rect.minY + large / 2), control: CGPoint(x: rect.maxX, y: rect.minY))
            path.addLine(to: CGPoint(x: rect.maxX - taper, y: rect.maxY - small))
            path.addQuadCurve(to: CGPoint(x: rect.midX, y: rect.maxY), control: CGPoint(x: rect.maxX - taper, y: rect.maxY))
            path.addQuadCurve(to: CGPoint(x: rect.minX + taper, y: rect.maxY - small), control: CGPoint(x: rect.minX + taper, y: rect.maxY))
            path.closeSubpath()
            return path
        }
        // Corners clockwise from the top left.
        let radii: [CGFloat]
        switch code {
        case "abd_ur": radii = [large, small, small, small]
        case "abd_ul": radii = [small, large, small, small]
        case "abd_ll": radii = [small, small, large, small]
        case "abd_lr": radii = [small, small, small, large]
        default: radii = Array(repeating: 5 * scale, count: 4)
        }
        var path = Path()
        path.move(to: CGPoint(x: rect.minX + radii[0], y: rect.minY))
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.maxY), radius: radii[1])
        path.addArc(tangent1End: CGPoint(x: rect.maxX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.maxY), radius: radii[2])
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.maxY), tangent2End: CGPoint(x: rect.minX, y: rect.minY), radius: radii[3])
        path.addArc(tangent1End: CGPoint(x: rect.minX, y: rect.minY), tangent2End: CGPoint(x: rect.maxX, y: rect.minY), radius: radii[0])
        path.closeSubpath()
        return path
    }
}

/// The body outline in the 120 x 250 body space: the right half of the picture, mirrored for the left.
private struct BodySilhouette: Shape {
    /// Curve segments from the neck down the outside to the crotch: end, first control, second control.
    private static let half: [(CGPoint, CGPoint, CGPoint)] = {
        let v: [[CGFloat]] = [
            [67, 40, 66, 34, 66, 38],       // neck
            [85, 48, 70, 46, 79, 45],       // shoulder slope
            [95, 66, 92, 50, 94, 57],       // shoulder
            [99, 98, 97, 76, 97, 88],       // upper arm, outer
            [108, 130, 103, 108, 106, 120], // forearm, outer
            [113, 145, 111, 135, 114, 140], // hand
            [106, 151, 113, 152, 109, 154],
            [102, 131, 104, 146, 103, 138], // wrist, inner
            [93, 101, 99, 120, 95, 110],    // forearm, inner
            [83, 72, 90, 91, 86, 80],       // upper arm, inner
            [78, 106, 82, 86, 78, 96],      // waist
            [83, 133, 78, 116, 83, 122],    // hip
            [76, 188, 84, 152, 77, 172],    // thigh, outer
            [74, 232, 82, 204, 75, 218],    // calf, outer
            [78, 243, 74, 237, 79, 239],    // foot
            [65, 244, 77, 248, 66, 248],
            [66, 232, 64, 240, 66, 237],
            [65, 190, 66, 214, 63, 204],    // calf, inner
            [60, 136, 65, 172, 62, 148],    // thigh, inner
        ]
        return v.map { (CGPoint(x: $0[0], y: $0[1]), CGPoint(x: $0[2], y: $0[3]), CGPoint(x: $0[4], y: $0[5])) }
    }()

    func path(in rect: CGRect) -> Path {
        let s = rect.width / 120
        func p(_ q: CGPoint, mirrored: Bool = false) -> CGPoint {
            CGPoint(x: rect.minX + (mirrored ? 120 - q.x : q.x) * s, y: rect.minY + q.y * s)
        }
        let start = CGPoint(x: 65, y: 31)
        var path = Path()
        path.move(to: p(start))
        for (end, c1, c2) in Self.half { path.addCurve(to: p(end), control1: p(c1), control2: p(c2)) }
        for index in Self.half.indices.reversed() {
            let (_, c1, c2) = Self.half[index]
            let previous = index == 0 ? start : Self.half[index - 1].0
            path.addCurve(to: p(previous, mirrored: true), control1: p(c2, mirrored: true), control2: p(c1, mirrored: true))
        }
        path.closeSubpath()
        return path
    }
}

private struct BodyHead: Shape {
    func path(in rect: CGRect) -> Path {
        let s = rect.width / 120
        return Path(ellipseIn: CGRect(x: rect.minX + 49 * s, y: rect.minY + 5 * s, width: 22 * s, height: 28 * s))
    }
}

/// Lines that tell the two views apart: collarbones and navel on the front, spine and buttocks behind.
private struct BodyDetails: Shape {
    let view: InjectionZone.View

    func path(in rect: CGRect) -> Path {
        let s = rect.width / 120
        func p(_ x: CGFloat, _ y: CGFloat) -> CGPoint { CGPoint(x: rect.minX + x * s, y: rect.minY + y * s) }
        var path = Path()
        func curve(_ from: CGPoint, _ to: CGPoint, _ control: CGPoint) {
            path.move(to: from)
            path.addQuadCurve(to: to, control: control)
        }
        if view == .front {
            curve(p(45, 51), p(57, 52), p(51, 54))
            curve(p(75, 51), p(63, 52), p(69, 54))
            curve(p(44, 70), p(58, 71), p(52, 77))
            curve(p(76, 70), p(62, 71), p(68, 77))
            path.addEllipse(in: CGRect(x: rect.minX + 59.2 * s, y: rect.minY + 105.4 * s, width: 1.6 * s, height: 1.6 * s))
        } else {
            curve(p(60, 42), p(60, 112), p(60, 76))
            curve(p(45, 55), p(52, 80), p(43, 76))
            curve(p(75, 55), p(68, 80), p(77, 76))
            curve(p(60, 122), p(60, 140), p(60, 130))
            curve(p(43, 136), p(59, 139), p(51, 145))
            curve(p(77, 136), p(61, 139), p(69, 145))
        }
        return path
    }
}
