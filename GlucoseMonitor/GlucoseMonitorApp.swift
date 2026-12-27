import SwiftUI
import UIKit

@main
struct GlucoseMonitorApp: App {
    @UIApplicationDelegateAdaptor(GlucoseMonitorAppDelegate.self) private var appDelegate
    @StateObject private var appState = AppState()

    @AppStorage(AppTheme.key) private var appTheme = AppTheme.system.rawValue

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(appState)
                .onAppear { (AppTheme(rawValue: appTheme) ?? .system).apply() }
                .onChange(of: appTheme) { (AppTheme(rawValue: $0) ?? .system).apply() }
        }
    }
}

// MARK: - Keyboard helpers (app-wide)

func hideKeyboard() {
    UIApplication.shared.sendAction(
        #selector(UIResponder.resignFirstResponder),
        to: nil, from: nil, for: nil
    )
}

extension View {
    /// Dismisses the keyboard when the user scrolls and adds a "Done" button
    /// in the keyboard toolbar - covers both scroll-away and tap-elsewhere UX.
    func dismissKeyboardOnInteraction() -> some View {
        self
            .scrollDismissesKeyboard(.interactively)
            .toolbar {
                ToolbarItemGroup(placement: .keyboard) {
                    Spacer()
                    Button("Done") { hideKeyboard() }
                }
            }
    }
}

extension View {
    /// Adds a bar with a hide-keyboard button that is part of the keyboard itself (an
    /// `inputAccessoryView` with the keyboard's own background), not a floating toolbar.
    /// Apply to a TextField; it attaches to the UIKit text view behind it.
    func keyboardHideAccessory() -> some View {
        background(KeyboardHideAccessoryAttacher().frame(width: 0, height: 0))
    }
}

private struct KeyboardHideAccessoryAttacher: UIViewRepresentable {
    func makeUIView(context: Context) -> FinderView { FinderView() }
    func updateUIView(_ uiView: FinderView, context: Context) { uiView.attachSoon() }

    final class FinderView: UIView {
        override func didMoveToWindow() {
            super.didMoveToWindow()
            attachSoon()
        }

        func attachSoon() {
            DispatchQueue.main.async { [weak self] in self?.attach() }
        }

        /// Walks up a few levels to the container shared with the TextField and attaches the
        /// accessory to the first UIKit text input found under it.
        private func attach() {
            var ancestor = superview
            for _ in 0..<6 {
                guard let current = ancestor else { return }
                if let input = Self.firstTextInput(in: current) {
                    Self.install(on: input)
                    return
                }
                ancestor = current.superview
            }
        }

        private static func firstTextInput(in view: UIView) -> UIView? {
            if view is UITextView || view is UITextField { return view }
            for sub in view.subviews {
                if let found = firstTextInput(in: sub) { return found }
            }
            return nil
        }

        private static func install(on input: UIView) {
            if let tv = input as? UITextView {
                guard !(tv.inputAccessoryView is HideKeyboardBar) else { return }
                tv.inputAccessoryView = HideKeyboardBar()
                if tv.isFirstResponder { tv.reloadInputViews() }
            } else if let tf = input as? UITextField {
                guard !(tf.inputAccessoryView is HideKeyboardBar) else { return }
                tf.inputAccessoryView = HideKeyboardBar()
                if tf.isFirstResponder { tf.reloadInputViews() }
            }
        }
    }
}

/// Keyboard-styled strip with a hide-keyboard button on the right.
private final class HideKeyboardBar: UIInputView {
    init() {
        super.init(frame: CGRect(x: 0, y: 0, width: 0, height: 44), inputViewStyle: .keyboard)
        autoresizingMask = .flexibleWidth
        let button = UIButton(type: .system)
        button.setImage(UIImage(systemName: "keyboard.chevron.compact.down",
                                withConfiguration: UIImage.SymbolConfiguration(pointSize: 20, weight: .regular)),
                        for: .normal)
        button.tintColor = .label
        button.accessibilityLabel = "Hide keyboard"
        button.addAction(UIAction { _ in hideKeyboard() }, for: .touchUpInside)
        button.translatesAutoresizingMaskIntoConstraints = false
        addSubview(button)
        NSLayoutConstraint.activate([
            button.trailingAnchor.constraint(equalTo: layoutMarginsGuide.trailingAnchor),
            button.centerYAnchor.constraint(equalTo: centerYAnchor),
            button.widthAnchor.constraint(equalToConstant: 44),
            button.heightAnchor.constraint(equalToConstant: 44),
        ])
    }

    required init?(coder: NSCoder) { fatalError("init(coder:) is not supported") }
}
