import SwiftUI

// MARK: - Root

struct WatchRootView: View {
    @ObservedObject private var session = WatchSessionReceiver.shared
    @Environment(\.scenePhase) private var scenePhase
    @State private var stored = GlanceStore.load()
    @State private var loading = false
    @State private var offline = false

    var body: some View {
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
                        offline: offline,
                        loading: loading,
                        onRefresh: { Task { await refresh() } }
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
        .task(id: session.generation) { await refresh() }
        .onChange(of: scenePhase) { _, phase in
            if phase == .active { Task { await refresh() } }
        }
        .onAppear { session.requestSessionIfNeeded() }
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

// MARK: - Glance

private struct GlanceView: View {
    let presentation: GlancePresentation
    let offline: Bool
    let loading: Bool
    let onRefresh: () -> Void

    private var p: GlancePresentation { presentation }

    private var badge: (label: String, color: Color)? {
        switch p.status {
        case "critical": return ("Critical", .red)
        case "low": return ("Low", .orange)
        case "high": return ("High", Color(red: 0.95, green: 0.65, blue: 0.1))
        case "normal": return ("Normal", .green)
        default: return nil
        }
    }

    var body: some View {
        ScrollView {
            VStack(spacing: 6) {
                HStack(alignment: .firstTextBaseline, spacing: 3) {
                    Text(p.valueText)
                        .font(.system(size: 40, weight: .bold, design: .rounded))
                        .foregroundStyle(p.isStale ? Color.secondary : Color.white)
                        .layoutPriority(1)
                    Text(p.unitLabel)
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 0)
                }
                .lineLimit(1)
                .minimumScaleFactor(0.6)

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

                if let at = p.readingAt {
                    (Text("\u{2022} ") + Text(at, style: .relative) + Text(" ago"))
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                if p.history.count >= 2 {
                    GlanceChart(history: p.history, forecastMmol: p.forecastMmol)
                        .frame(height: 48)
                }

                if let prediction = p.predictionText {
                    Text("In 2h: \(prediction)")
                        .font(.system(size: 14, weight: .semibold, design: .rounded))
                        .frame(maxWidth: .infinity, alignment: .leading)
                }

                HStack(spacing: 5) {
                    TileView(title: "COB", amount: p.cobText, icon: "fork.knife", color: .orange)
                    TileView(title: "IOB", amount: p.iobText, icon: "syringe.fill",
                             color: Color(red: 0.25, green: 0.6, blue: 1))
                }

                if let stale = p.stale {
                    BannerView(banner: stale, tint: .orange)
                }
                if let strip = p.strip {
                    BannerView(banner: strip, tint: strip.urgent ? .red : .green)
                }

                if offline {
                    Text("Can't reach the server")
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                }

                Button(action: onRefresh) {
                    if loading {
                        ProgressView()
                    } else {
                        Label("Refresh", systemImage: "arrow.clockwise")
                            .font(.caption)
                    }
                }
                .disabled(loading)
            }
            .padding(.horizontal, 4)
        }
        .background(Color(red: 0.098, green: 0.129, blue: 0.188).ignoresSafeArea())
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
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(8)
        .background(tint.opacity(0.2))
        .clipShape(RoundedRectangle(cornerRadius: 10))
        .overlay(RoundedRectangle(cornerRadius: 10).strokeBorder(tint.opacity(0.5), lineWidth: 1))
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
