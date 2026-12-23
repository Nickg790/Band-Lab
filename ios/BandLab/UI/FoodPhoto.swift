import SwiftUI
import PhotosUI
import UIKit

// Food-photo capture for the Food page. The camera uses UIImagePickerController (needs the camera
// permission, which the app already has); the photo library uses SwiftUI's PhotosPicker, which runs
// out of process and needs no library permission. Picked images are re-encoded before upload (see
// foodUploadJPEG) so no original file — or its EXIF/GPS — ever leaves the phone.

/// A camera sheet that hands back the captured photo as a UIImage.
struct CameraPicker: UIViewControllerRepresentable {
    let onImage: (UIImage) -> Void
    @Environment(\.dismiss) private var dismiss

    func makeUIViewController(context: Context) -> UIImagePickerController {
        let picker = UIImagePickerController()
        picker.sourceType = .camera
        picker.delegate = context.coordinator
        return picker
    }

    func updateUIViewController(_ picker: UIImagePickerController, context: Context) {}

    func makeCoordinator() -> Coordinator { Coordinator(self) }

    final class Coordinator: NSObject, UIImagePickerControllerDelegate, UINavigationControllerDelegate {
        let parent: CameraPicker
        init(_ parent: CameraPicker) { self.parent = parent }

        func imagePickerController(_ picker: UIImagePickerController,
                                   didFinishPickingMediaWithInfo info: [UIImagePickerController.InfoKey: Any]) {
            if let image = info[.originalImage] as? UIImage { parent.onImage(image) }
            parent.dismiss()
        }

        func imagePickerControllerDidCancel(_ picker: UIImagePickerController) {
            parent.dismiss()
        }
    }
}

extension UIImage {
    /// A downscaled, re-encoded JPEG for upload. Redrawing into a fresh bitmap drops all metadata
    /// (including any GPS/EXIF tag from the camera or library); ~1024 px on the long side keeps the
    /// file small so the request stays quick. Returns nil only if rendering fails.
    func foodUploadJPEG(maxDimension: CGFloat = 1024, quality: CGFloat = 0.6) -> Data? {
        let longest = max(size.width, size.height)
        guard longest > 0 else { return nil }
        let factor = longest > maxDimension ? maxDimension / longest : 1
        let target = CGSize(width: (size.width * factor).rounded(),
                            height: (size.height * factor).rounded())
        let format = UIGraphicsImageRendererFormat.default()
        format.scale = 1        // target is already in pixels, not points
        format.opaque = true
        let redrawn = UIGraphicsImageRenderer(size: target, format: format).image { _ in
            draw(in: CGRect(origin: .zero, size: target))
        }
        return redrawn.jpegData(compressionQuality: quality)
    }
}
