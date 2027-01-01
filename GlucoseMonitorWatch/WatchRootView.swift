import SwiftUI

// MARK: - Root

struct WatchRootView: View {
    @ObservedObject private var session = WatchSessionReceiver.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var stored = GlanceStore.load()
    @State private var loading = false
    @State private var offline = false
    /// 0 = connection screen (swipe right to reach it), 1 = the glance.
    @State private var page = 1

    var body: some View {
        TabView(selection: $page) {
            StatusView(signedIn: session.isSignedIn, lastFetch: stored?.fetchedAt,
                       refreshing: loading, onRefresh: { await refresh() })
                .tag(0)
            mainContent.tag(1)
        }
        .tabViewStyle(.page(indexDisplayMode: .automatic))
        .task(id: session.generation) { await refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refresh() } }
        }
        .onAppear { session.requestSessionIfNeeded() }
    }

    private var mainContent: some View {
        Group {
            if !session.isSignedIn {
                ConnectView { session.requestSessionIfNeeded() }
            } else if let stored {
                // Re-evaluated every 30 s so the age, greying and expired advice update without a fetch.
                TimelineView(.periodic(from: .now, by: 30)) { context in
                    GlanceView(
                        presentation: GlancePresentation(glance: stored.glance, now: context.date,
                                                         fetchedAt: stored.fetchedAt,
                                                         lastAttemptFailed: GlanceStore.lastAttemptFailed(),
                                                         unit: displayUnit),
                        offline: offline
                    )
                }
            } else {
                VStack(spacing: 8) {
                    ProgressView()
                    Text(offline ? "Can't reach the server" : "Loading…")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                    if offline {
                        Button("Try again") { Task { await refresh() } }
                    }
                }
            }
        }
    }

    private var displayUnit: String {
        GlucoseMonitorAPI.sharedDefaults().string(forKey: GlucoseMonitorAPI.StorageKey.glucoseDisplayUnit) ?? "mmol/L"
    }

    @MainActor
    private func refresh() async {
        stored = GlanceStore.load()
        guard session.isSignedIn, !loading else { return }
        loading = true
        defer { loading = false }
        offline = !(await GlanceRefresher.refresh())
        stored = GlanceStore.load()
    }
}

// MARK: - Connection

/// The screen left of the glance: which server the watch talks to, whether it answers, and a Refresh button.
private struct StatusView: View {
    let signedIn: Bool
    let lastFetch: Date?
    let refreshing: Bool
    let onRefresh: () async -> Void

    @State private var result: ServerCheck.Result?
    @State private var checking = false

    private var host: String {
        URL(string: GlucoseMonitorAPI.effectiveBackendBaseURL())?.host ?? GlucoseMonitorAPI.effectiveBackendBaseURL()
    }

    var body: some View {
        VStack(spacing: 6) {
            Text(host)
                .font(.system(size: 11, design: .rounded))
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.5)
            row("Server", value: serverText, color: serverColor)
            row("Session", value: signedIn ? "Signed in" : "Not connected", color: signedIn ? .green : .orange)
            if let lastFetch {
                HStack(spacing: 0) {
                    Text("Updated ").foregroundStyle(.secondary)
                    Text(lastFetch, style: .relative).foregroundStyle(.white)
                    Text(" ago").foregroundStyle(.secondary)
                }
                .font(.system(size: 11, design: .rounded))
                .lineLimit(1)
                .minimumScaleFactor(0.6)
            }
            Button {
                Task { await run() }
            } label: {
                Label("Refresh", systemImage: "arrow.clockwise")
            }
            .disabled(checking || refreshing)
        }
        .padding(.horizontal, 8)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(Color(red: 0.098, green: 0.129, blue: 0.188).ignoresSafeArea())
        .task { await check() }
    }

    private func row(_ title: String, value: String, color: Color) -> some View {
        HStack {
            Text(title).foregroundStyle(.secondary)
            Spacer(minLength: 4)
            Text(value).foregroundStyle(color).bold()
        }
        .font(.system(size: 12, design: .rounded))
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }

    private var serverText: String {
        if checking { return "Checking…" }
        switch result {
        case nil: return "-"
        case .reachable(let ms): return "OK \(ms) ms"
        case .unreachable(let reason): return reason
        }
    }

    private var serverColor: Color {
        if checking { return .secondary }
        switch result {
        case nil: return .secondary
        case .reachable: return .green
        case .unreachable: return .red
        }
    }

    private func check() async {
        checking = true
        result = await ServerCheck.run()
        checking = false
    }

    private func run() async {
        await check()
        await onRefresh()
    }
}

/// Asks the server's public health endpoint; any HTTP answer means the address is reachable.
enum ServerCheck {
    enum Result: Equatable {
        case reachable(ms: Int)
        case unreachable(String)
    }

    static func run() async -> Result {
        guard let url = URL(string: GlucoseMonitorAPI.effectiveBackendBaseURL() + "/actuator/health") else {
            return .unreachable("Bad address")
        }
        var req = URLRequest(url: url)
        req.timeoutInterval = 8
        let start = Date()
        do {
            let (_, resp) = try await URLSession.shared.data(for: req)
            guard let http = resp as? HTTPURLResponse else { return .unreachable("No answer") }
            let ms = Int(Date().timeIntervalSince(start) * 1000)
            // Cloudflare answers 530/1033 when the tunnel behind the address is down.
            return http.statusCode >= 500 ? .unreachable("HTTP \(http.statusCode)") : .reachable(ms: ms)
        } catch let error as URLError {
            switch error.code {
            case .timedOut: return .unreachable("Timed out")
            case .notConnectedToInternet: return .unreachable("No internet")
            case .cannotFindHost, .dnsLookupFailed: return .unreachable("Host not found")
            default: return .unreachable("Can't connect")
            }
        } catch {
            return .unreachable("Can't connect")
        }
    }
}

// MARK: - Glance

private struct GlanceView: View {
    let presentation: GlancePresentation
    let offline: Bool

    private var p: GlancePresentation { presentation }

    private var badge: (label: String, color: Color)? {
        guard let status = p.status, let label = GlucoseBand.label(status) else { return nil }
        switch status {
        case GlucoseBand.urgentLow, "critical": return (label, .red)
        case GlucoseBand.low: return (label, .orange)
        case GlucoseBand.high: return (label, Color(red: 0.95, green: 0.65, blue: 0.1))
        case GlucoseBand.veryHigh: return (label, Color(red: 0.95, green: 0.4, blue: 0.05))
        default: return (label, .green)
        }
    }

    /// An urgent alert or old data: the banner takes the place of the chart and tiles, as nothing scrolls.
    private var alertOnly: Bool { p.stale != nil || p.strip?.urgent == true }

    var body: some View {
        VStack(spacing: 4) {
            headline
            // With an alert the badge and trend give their room to the advice, which must not be cut.
            if !alertOnly {
                statusRow
            }
            ageLine

            if alertOnly {
                if let stale = p.stale {
                    BannerView(banner: stale, tint: .orange)
                }
                if let strip = p.strip {
                    BannerView(banner: strip, tint: strip.urgent ? .red : .green)
                }
                Spacer(minLength: 0)
            } else {
                // Takes whatever height is left, so smaller watches get a shorter chart, not a scroll.
                if p.history.count >= 2 {
                    GlanceChart(history: p.history, forecastMmol: p.forecastMmol)
                        .frame(maxHeight: .infinity)
                } else {
                    Spacer(minLength: 0)
                }

                if let prediction = p.predictionText {
                    line("In 2h: \(prediction)")
                }
                if let strip = p.strip {
                    line(strip.title).foregroundStyle(.green)
                }

                HStack(spacing: 5) {
                    TileView(title: "COB", amount: p.cobText, icon: "fork.knife", color: .orange)
                    TileView(title: "IOB", amount: p.iobText, icon: "syringe.fill",
                             color: Color(red: 0.25, green: 0.6, blue: 1))
                }
            }

            if offline {
                line("Can't reach the server").foregroundStyle(.secondary)
            }
        }
        // Starts just under the clock; the bottom margin keeps the tiles clear of the rounded corners.
        .padding(.horizontal, 8)
        .padding(.top, 24)
        .padding(.bottom, 10)
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .top)
        .ignoresSafeArea(edges: .vertical)
        .background(Color(red: 0.098, green: 0.129, blue: 0.188).ignoresSafeArea())
    }

    private func line(_ text: String) -> some View {
        Text(text)
            .font(.system(size: 12, weight: .semibold, design: .rounded))
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var headline: some View {
        HStack(alignment: .firstTextBaseline, spacing: 3) {
            Text(p.valueText)
                .font(.system(size: alertOnly ? 28 : 36, weight: .bold, design: .rounded))
                .foregroundStyle(p.isStale ? Color.secondary : Color.white)
                .layoutPriority(1)
            Text(p.unitLabel)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }

    private var statusRow: some View {
        HStack(spacing: 5) {
            if let badge {
                Text("\u{25CF} \(badge.label)")
                    .font(.system(size: 11, weight: .semibold))
                    .foregroundStyle(badge.color)
                    .padding(.horizontal, 6)
                    .padding(.vertical, 2)
                    .background(badge.color.opacity(0.18), in: Capsule())
            }
            if !p.isStale, let trend = p.trendText {
                Text(trend)
                    .font(.system(size: 12, weight: .semibold))
                    .foregroundStyle(.cyan)
            }
            Spacer(minLength: 0)
        }
        .lineLimit(1)
        .minimumScaleFactor(0.6)
    }

    @ViewBuilder private var ageLine: some View {
        if let at = p.readingAt {
            (Text("\u{2022} ") + Text(at, style: .relative) + Text(" ago"))
                .font(.caption2)
                .foregroundStyle(.secondary)
                .lineLimit(1)
                .minimumScaleFactor(0.6)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

/// The phone dashboard's banner: bold headline over one detail line, tinted.
private struct BannerView: View {
    let banner: GlancePresentation.Banner
    let tint: Color

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            Text(banner.title)
                .font(.footnote.bold())
            if !banner.detail.isEmpty {
                Text(banner.detail)
                    .font(.caption2)
                    .foregroundStyle(.secondary)
            }
        }
        // Long advice shrinks to fit rather than being cut off.
        .minimumScaleFactor(0.6)
        .layoutPriority(1)
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(6)
        .background(tint.opacity(0.2))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(tint.opacity(0.5), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

/// The home widget's COB / IOB tile.
private struct TileView: View {
    let title: String
    let amount: String
    let icon: String
    let color: Color

    var body: some View {
        HStack(spacing: 4) {
            Image(systemName: icon).font(.system(size: 11, weight: .semibold)).foregroundStyle(color)
            VStack(alignment: .leading, spacing: 0) {
                Text(title).font(.system(size: 9)).foregroundStyle(.secondary)
                Text(amount).font(.system(size: 13, weight: .bold))
            }
            .lineLimit(1)
            .minimumScaleFactor(0.6)
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 6)
        .padding(.vertical, 4)
        .frame(maxWidth: .infinity)
        .background(color.opacity(0.14), in: RoundedRectangle(cornerRadius: 9))
        .overlay(RoundedRectangle(cornerRadius: 9).strokeBorder(color.opacity(0.55), lineWidth: 1))
        .accessibilityElement(children: .combine)
    }
}

// MARK: - Not connected

private struct ConnectView: View {
    let onRetry: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            Image(systemName: "iphone.and.arrow.forward")
                .font(.title2)
                .foregroundStyle(.secondary)
            Text("Open the app on your iPhone to connect")
                .font(.caption2)
                .foregroundStyle(.secondary)
                .multilineTextAlignment(.center)
            Button("Try again", action: onRetry)
                .font(.caption)
        }
        .padding()
    }
}
