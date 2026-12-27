import AVFoundation
import SwiftUI
import UIKit

/// Camera permission gate used before opening the meal camera.
enum FoodCameraAuth {
    static func requestAndRun(onAuthorized: @escaping () -> Void, onDenied: @escaping () -> Void = {}) {
        switch AVCaptureDevice.authorizationStatus(for: .video) {
        case .authorized:
            onAuthorized()
        case .notDetermined:
            AVCaptureDevice.requestAccess(for: .video) { granted in
                DispatchQueue.main.async {
                    if granted { onAuthorized() } else { onDenied() }
                }
            }
        default:
            if let url = URL(string: UIApplication.openSettingsURLString) {
                UIApplication.shared.open(url)
            }
            onDenied()
        }
    }
}

/// Camera or library, as a bottom mini window in the app's style. Presented through UIKit so any screen
/// can ask for it without holding state.
enum FoodSourcePicker {
    static func present(title: String = "Add food", hint: String? = nil,
                        onCamera: @escaping () -> Void, onLibrary: @escaping () -> Void) {
        guard let presenter = topViewController() else { return }
        weak var shown: UIViewController?
        // The camera can only be presented once this window has gone.
        let close: (@escaping () -> Void) -> Void = { then in shown?.dismiss(animated: true, completion: then) }
        let host = UIHostingController(rootView: PhotoSourceSheet(
            title: title, hint: hint,
            onCamera: { close(onCamera) },
            onLibrary: { close(onLibrary) },
            onCancel: { close({}) }))
        host.modalPresentationStyle = .pageSheet
        if let sheet = host.sheetPresentationController {
            sheet.detents = [.custom { _ in PhotoSourceSheet.height }]
        }
        shown = host
        presenter.present(host, animated: true)
    }

    private static func topViewController() -> UIViewController? {
        let root = UIApplication.shared.connectedScenes
            .compactMap { $0 as? UIWindowScene }
            .flatMap(\.windows)
            .first { $0.isKeyWindow }?
            .rootViewController
        return root.map(topMost(from:))
    }

    private static func topMost(from controller: UIViewController) -> UIViewController {
        if let presented = controller.presentedViewController {
            return topMost(from: presented)
        }
        if let nav = controller as? UINavigationController, let visible = nav.visibleViewController {
            return topMost(from: visible)
        }
        if let tab = controller as? UITabBarController, let selected = tab.selectedViewController {
            return topMost(from: selected)
        }
        return controller
    }
}

struct PhotoSourceSheet: View {
    static let height: CGFloat = 270

    let title: String
    let hint: String?
    let onCamera: () -> Void
    let onLibrary: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 10) {
            VStack(spacing: 4) {
                Text(title).font(.headline)
                if let hint {
                    Text(hint).font(.subheadline).foregroundStyle(.secondary)
                }
            }
            .padding(.bottom, 4)
            button("Take Photo", icon: "camera.fill", primary: true, action: onCamera)
            button("Choose from Library", icon: "photo.on.rectangle", primary: false, action: onLibrary)
            Button("Cancel", action: onCancel)
                .font(.body)
                .foregroundStyle(.secondary)
                .frame(minHeight: 40)
        }
        .padding(16)
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(DashboardTheme.background.ignoresSafeArea())
    }

    private func button(_ text: String, icon: String, primary: Bool, action: @escaping () -> Void) -> some View {
        Button(action: action) {
            Label(text, systemImage: icon).frame(maxWidth: .infinity, minHeight: 50)
        }
        .buttonStyle(CardButtonStyle(isPrimary: primary, expands: true))
    }
}

// MARK: - Camera Picker

struct CameraPickerView: UIViewControllerRepresentable {
    @Binding var isPresented: Bool
    var sourceType: UIImagePickerController.SourceType = .camera
    /// Shown over the live camera: which angle to shoot from.
    var hint: String?
    let onCapture: (UIImage) -> Void

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = UIImagePickerController.isSourceTypeAvailable(sourceType) ? sourceType : .photoLibrary
        picker.delegate = context.coordinator
        if let hint, picker.sourceType == .camera { picker.cameraOverlayView = Self.overlay(hint) }
        return picker
    }

    /// A label under the top bar; it takes no touches, so the camera controls stay usable.
    private static func overlay(_ text: String) -> UIView {
        let screen = UIScreen.main.bounds
        let overlay = UIView(frame: screen)
        overlay.isUserInteractionEnabled = false
        let label = UILabel(frame: CGRect(x: 24, y: 120, width: screen.width - 48, height: 36))
        label.text = text
        label.textAlignment = .center
        label.font = .preferredFont(forTextStyle: .headline)
        label.textColor = .white
        label.backgroundColor = UIColor.black.withAlphaComponent(0.55)
        label.layer.cornerRadius = 18
        label.clipsToBounds = true
        overlay.addSubview(label)
        return overlay
    }

    func updateUIViewController(_ uiViewController: UIImagePickerController, context: Context) {}

    class Coordinator: NSObject, UINavigationControllerDelegate, UIImagePickerControllerDelegate {
        let parent: CameraPickerView
        init(_ parent: CameraPickerView) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            guard let image = info[.originalImage] as? UIImage else {
                parent.isPresented = false
                return
            }
            // The photo goes to the backend only (object storage), never into the photo library.
            parent.onCapture(image)
            parent.isPresented = false
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.isPresented = false
        }
    }
}
