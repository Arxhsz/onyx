// Copied from the iPhone app by sync_ios.py. Change it there, not here.
// Makes pictures small before they go to the PC, which keeps at most 1600 points anyway. Everything here works off the main thread
// and never unpacks a whole 48-megapixel photo. The iPhone and the Mac app share this file.
import ImageIO
import SwiftUI
import UniformTypeIdentifiers

enum Shrink {
    static let most = 1600

    /// A preview in a few milliseconds: most photos carry one.
    static func preview(_ data: Data) async -> CGImage? {
        await Task.detached(priority: .userInitiated) { read(data, 240, whole: false) }.value
    }

    /// What is sent.
    static func jpeg(_ data: Data) async -> Data? {
        await Task.detached(priority: .userInitiated) {
            guard let image = read(data, most, whole: true), let page = onWhite(image) else { return nil }
            let out = NSMutableData()
            guard let file = CGImageDestinationCreateWithData(out, UTType.jpeg.identifier as CFString, 1, nil) else { return nil }
            CGImageDestinationAddImage(file, page, [kCGImageDestinationLossyCompressionQuality: 0.85] as CFDictionary)
            return CGImageDestinationFinalize(file) ? out as Data : nil
        }.value
    }

    private static func read(_ data: Data, _ longest: Int, whole: Bool) -> CGImage? {
        guard let source = CGImageSourceCreateWithData(data as CFData, [kCGImageSourceShouldCache: false] as CFDictionary) else { return nil }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            whole ? kCGImageSourceCreateThumbnailFromImageAlways : kCGImageSourceCreateThumbnailFromImageIfAbsent: true,
            kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceShouldCacheImmediately: true, kCGImageSourceThumbnailMaxPixelSize: longest] as CFDictionary)
    }

    /// Without transparency and in plain colors, which every reader of JPEG shows alike.
    private static func onWhite(_ image: CGImage) -> CGImage? {
        guard let space = CGColorSpace(name: CGColorSpace.sRGB),
              let page = CGContext(data: nil, width: image.width, height: image.height, bitsPerComponent: 8, bytesPerRow: 0, space: space, bitmapInfo: CGImageAlphaInfo.noneSkipLast.rawValue) else { return nil }
        let all = CGRect(x: 0, y: 0, width: image.width, height: image.height)
        page.setFillColor(CGColor(red: 1, green: 1, blue: 1, alpha: 1))
        page.fill(all)
        page.draw(image, in: all)
        return page.makeImage()
    }
}

/// A picture in the message box. It is there at once; a ring runs over it until the PC has it.
struct AttachedPicture: View {
    let image: UIImage?
    let going: Bool
    let size: CGFloat

    var body: some View {
        ZStack {
            Color.raised
            #if os(macOS)
            if let image { Image(nsImage: image).resizable().scaledToFill() }
            #else
            if let image { Image(uiImage: image).resizable().scaledToFill() }
            #endif
            if going { Color.black.opacity(0.4); OnyxSpinner(size: size * 0.45).foregroundStyle(.white) }
        }
        .frame(width: size, height: size).clipShape(.rect(cornerRadius: size * 0.22))
        .animation(.easeOut(duration: 0.2), value: going)
    }
}

/// The name of a chat. One that the AI has just made is written letter by letter.
struct ChatTitle: View {
    @Environment(\.accessibilityReduceMotion) private var still
    let name: String
    let began: Date?
    static let pace = 0.032  // seconds for a letter

    var body: some View {
        if let began, !still {
            TimelineView(.periodic(from: began, by: Self.pace)) { time in
                let n = Int(time.date.timeIntervalSince(began) / Self.pace)
                Text(n < name.count ? String(name.prefix(max(0, n))) + " \u{25CF}" : name)
            }
            .accessibilityLabel(name)
        } else { Text(name) }
    }
}
