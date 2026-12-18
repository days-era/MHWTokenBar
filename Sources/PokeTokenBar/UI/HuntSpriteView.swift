import ImageIO
import SwiftUI

/// Decoded hunt artwork, keyed by file path. Images are read from the `hunt-assets` folder once
/// and kept for the life of the app; a missing or unreadable file is remembered as absent so the
/// disk is not hit again on every render.
@MainActor
final class HuntImageCache {
    static let shared = HuntImageCache()

    struct Animation {
        let frames: [CGImage]
        let frameDuration: Double
        let loop: Bool
    }

    private var icons: [String: CGImage?] = [:]
    private var animations: [String: Animation?] = [:]

    func icon(at url: URL) -> CGImage? {
        if let cached = icons[url.path] { return cached }
        let image = Self.decode(url)
        icons[url.path] = image
        return image
    }

    /// The frames of a sprite sheet, given the URL of its JSON.
    func animation(at jsonURL: URL) -> Animation? {
        if let cached = animations[jsonURL.path] { return cached }
        let animation = Self.loadAnimation(jsonURL)
        animations[jsonURL.path] = animation
        return animation
    }

    private static func decode(_ url: URL) -> CGImage? {
        guard let source = CGImageSourceCreateWithURL(url as CFURL, nil) else { return nil }
        return CGImageSourceCreateImageAtIndex(source, 0, nil)
    }

    private static func loadAnimation(_ jsonURL: URL) -> Animation? {
        guard let data = try? Data(contentsOf: jsonURL),
              let sheet = try? JSONDecoder().decode(HuntSpriteSheet.self, from: data),
              HuntAssets.isSafeName(sheet.image) else { return nil }
        let imageURL = jsonURL.deletingLastPathComponent().appendingPathComponent(sheet.image)
        guard let image = decode(imageURL),
              sheet.fits(pixelWidth: image.width, pixelHeight: image.height) else { return nil }
        var frames: [CGImage] = []
        for index in 0..<sheet.frames {
            let origin = sheet.frameOrigin(index)
            let rect = CGRect(x: origin.x, y: origin.y, width: sheet.frameWidth, height: sheet.frameHeight)
            guard let frame = image.cropping(to: rect) else { return nil }
            frames.append(frame)
        }
        guard !frames.isEmpty else { return nil }
        return Animation(frames: frames, frameDuration: sheet.frameDuration, loop: sheet.loop)
    }
}

/// A monster's animated idle sprite, or nothing when there is no sprite sheet for it.
@MainActor
struct HuntSpriteView: View {
    let monsterID: String
    let height: CGFloat

    var body: some View {
        if let url = HuntAssets.spriteSheetURL(monsterID: monsterID),
           let animation = HuntImageCache.shared.animation(at: url) {
            TimelineView(.periodic(from: .now, by: animation.frameDuration)) { context in
                let step = Int(context.date.timeIntervalSinceReferenceDate / animation.frameDuration)
                let index = animation.loop
                    ? step % animation.frames.count
                    : min(step, animation.frames.count - 1)
                Image(decorative: animation.frames[index], scale: 1)
                    .interpolation(.none)   // pixel art: keep hard edges when scaled
                    .resizable()
                    .scaledToFit()
                    .frame(height: height)
            }
        }
    }
}

/// An icon from the `hunt-assets` folder, or a system symbol when the file is not there.
@MainActor
struct HuntIconView: View {
    let url: URL?
    let fallbackSystemName: String
    let size: CGFloat

    var body: some View {
        if let url, let image = HuntImageCache.shared.icon(at: url) {
            Image(decorative: image, scale: 1)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
        } else {
            Image(systemName: fallbackSystemName)
                .resizable()
                .scaledToFit()
                .frame(width: size, height: size)
                .foregroundStyle(.secondary)
        }
    }
}
