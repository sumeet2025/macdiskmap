import SwiftUI
import AppKit
import CoreImage
import CoreImage.CIFilterBuiltins

enum QRCode {
    /// Renders `string` as a crisp black-on-white QR code with Core Image.
    static func image(for string: String, scale: CGFloat = 10) -> NSImage? {
        let filter = CIFilter.qrCodeGenerator()
        filter.message = Data(string.utf8)
        filter.correctionLevel = "M"
        guard let output = filter.outputImage else { return nil }

        // Draw onto an opaque white background so the code scans in dark mode too.
        let white = CIImage(color: CIColor(red: 1, green: 1, blue: 1)).cropped(to: output.extent)
        let composed = output.composited(over: white)
        let scaled = composed.transformed(by: CGAffineTransform(scaleX: scale, y: scale))

        let context = CIContext()
        guard let cgImage = context.createCGImage(scaled, from: scaled.extent) else { return nil }
        return NSImage(cgImage: cgImage, size: NSSize(width: scaled.extent.width, height: scaled.extent.height))
    }
}

struct QRCodeView: View {
    let content: String
    var size: CGFloat = 150

    var body: some View {
        Group {
            if let image = QRCode.image(for: content) {
                Image(nsImage: image)
                    .interpolation(.none)
                    .resizable()
            } else {
                Rectangle().fill(Color.gray.opacity(0.2))
            }
        }
        .frame(width: size, height: size)
        .padding(6)
        .background(Color.white, in: RoundedRectangle(cornerRadius: 6))
    }
}
