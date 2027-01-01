import SwiftUI

/// A short message that slides in at the top of the screen and leaves by itself: saved, failed, no connection.
struct Banner: Identifiable, Equatable {
    enum Kind { case success, error, warning, info }

    let id = UUID()
    let kind: Kind
    let text: String

    /// How long it stays; errors are given more time to be read.
    var duration: TimeInterval { kind == .error ? 6 : kind == .warning ? 5 : 3 }

    var icon: String {
        switch kind {
        case .success: return "checkmark.circle.fill"
        case .error: return "exclamationmark.octagon.fill"
        case .warning: return "exclamationmark.triangle.fill"
        case .info: return "info.circle.fill"
        }
    }

    var tint: Color {
        switch kind {
        case .success: return DashboardTheme.good
        case .error: return Color(red: 0.96, green: 0.36, blue: 0.38)
        case .warning: return .orange
        case .info: return DashboardTheme.line
        }
    }

    /// The old inline statuses were plain strings: "OK: saved." succeeded, anything else failed.
    /// Their prefix goes, the banner's icon and colour say the same.
    static func fromStatus(_ status: String) -> Banner? {
        let trimmed = status.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return nil }
        for (prefix, kind) in [("OK:", Kind.success), ("Error:", Kind.error)] where trimmed.hasPrefix(prefix) {
            let rest = trimmed.dropFirst(prefix.count).trimmingCharacters(in: .whitespaces)
            return Banner(kind: kind, text: rest.prefix(1).uppercased() + rest.dropFirst())
        }
        return Banner(kind: .error, text: trimmed)
    }
}

/// Where banners are posted from anywhere in the app. Only the topmost screen that hosts banners shows them,
/// so a sheet's banner is not drawn twice (once on the sheet, once on the page under it).
@MainActor
final class BannerCenter: ObservableObject {
    static let shared = BannerCenter()

    @Published private(set) var current: Banner?
    @Published private(set) var hosts: [UUID] = []
    private var hideTask: Task<Void, Never>?

    func show(_ banner: Banner) {
        hideTask?.cancel()
        withAnimation(.spring(response: 0.4, dampingFraction: 0.82)) { current = banner }
        hideTask = Task { [weak self] in
            try? await Task.sleep(nanoseconds: UInt64(banner.duration * 1_000_000_000))
            guard !Task.isCancelled else { return }
            self?.dismiss(banner)
        }
    }

    func show(_ kind: Banner.Kind, _ text: String) { show(Banner(kind: kind, text: text)) }

    func dismiss(_ banner: Banner? = nil) {
        guard banner == nil || current == banner else { return }
        hideTask?.cancel()
        withAnimation(.easeInOut(duration: 0.25)) { current = nil }
    }

    func register(_ host: UUID) { hosts.append(host) }
    func unregister(_ host: UUID) { hosts.removeAll { $0 == host } }
}

private struct BannerView: View {
    let banner: Banner
    let onDismiss: () -> Void

    var body: some View {
        HStack(alignment: .center, spacing: 12) {
            Image(systemName: banner.icon)
                .font(.title3)
                .foregroundStyle(banner.tint)
            Text(banner.text)
                .font(.subheadline.weight(.medium))
                .foregroundStyle(.primary)
                .multilineTextAlignment(.leading)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
        .background(DashboardTheme.card, in: RoundedRectangle(cornerRadius: 16, style: .continuous))
        .overlay(RoundedRectangle(cornerRadius: 16, style: .continuous).stroke(banner.tint.opacity(0.55), lineWidth: 1))
        .shadow(color: banner.tint.opacity(0.25), radius: 12, y: 4)
        .padding(.horizontal, 16)
        .padding(.top, 6)
        .onTapGesture(perform: onDismiss)
        .gesture(DragGesture(minimumDistance: 8).onEnded { if $0.translation.height < -8 { onDismiss() } })
        .accessibilityElement(children: .combine)
        .accessibilityAddTraits(.isStaticText)
    }
}

private struct BannerHost: ViewModifier {
    @ObservedObject private var center = BannerCenter.shared
    @State private var id = UUID()

    func body(content: Content) -> some View {
        content
            .overlay(alignment: .top) {
                if center.hosts.last == id, let banner = center.current {
                    BannerView(banner: banner) { center.dismiss(banner) }
                        .transition(.move(edge: .top).combined(with: .opacity))
                        .id(banner.id)
                }
            }
            .onAppear { center.register(id) }
            .onDisappear { center.unregister(id) }
    }
}

private struct StatusBanner: ViewModifier {
    let status: String

    func body(content: Content) -> some View {
        content.onChange(of: status) { value in
            if let banner = Banner.fromStatus(value) { BannerCenter.shared.show(banner) }
        }
    }
}

extension View {
    /// Shows posted banners at the top of this screen. Put it on the root and on every sheet or full-screen cover.
    func bannerHost() -> some View { modifier(BannerHost()) }

    /// Turns a status string (it used to be printed under the form) into a banner whenever it changes.
    func statusBanner(_ status: String) -> some View { modifier(StatusBanner(status: status)) }
}
