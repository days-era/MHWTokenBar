import Foundation

// Hunt-mode artwork is not part of the app: it is read from a `hunt-assets` folder in the state
// directory, so art can be added, replaced or removed without a rebuild and never has to be
// committed. Every image is optional — the UI falls back to text and system symbols.
//
//   hunt-assets/
//     monsters/<monster id>-idle@3x.json + .png   animated sprite sheet (@3x, @2x, @1x or no suffix)
//     weapons/<weapon id>.png                     weapon icon
//     elements/<element>.png                      water, ice, fire, dragon, thunder
//     materials/<material id>.png                 material icon

/// The sidecar JSON of a sprite sheet: a grid of equally sized frames, read left to right and
/// top to bottom.
struct HuntSpriteSheet: Codable, Sendable, Equatable {
    /// File name of the image, next to the JSON.
    var image: String
    var frameWidth: Int
    var frameHeight: Int
    var frames: Int
    var columns: Int
    var rows: Int
    var frameDurationMs: Int
    var loop: Bool

    /// Top-left pixel of a frame.
    func frameOrigin(_ index: Int) -> (x: Int, y: Int) {
        let perRow = max(columns, 1)
        return (x: (index % perRow) * frameWidth, y: (index / perRow) * frameHeight)
    }

    /// Whether an image of this pixel size really holds the grid the JSON describes. Checked
    /// before any cropping so a mismatched pair of files shows nothing instead of garbage.
    func fits(pixelWidth: Int, pixelHeight: Int) -> Bool {
        guard frameWidth > 0, frameHeight > 0, frames > 0, columns > 0, rows > 0 else { return false }
        guard frames <= columns * rows, frames <= 1_000 else { return false }
        return columns * frameWidth <= pixelWidth && rows * frameHeight <= pixelHeight
    }

    /// Seconds per frame, kept inside a range a timer can honour.
    var frameDuration: Double { Double(min(max(frameDurationMs, 16), 10_000)) / 1_000 }
}

enum HuntAssets {
    static func root() -> URL {
        AppStatePaths.directory().appendingPathComponent("hunt-assets", isDirectory: true)
    }

    /// Scale suffixes, sharpest first.
    private static let scaleSuffixes = ["@3x", "@2x", "@1x", ""]

    /// The JSON of a monster's idle sprite sheet, or nil when there is none.
    static func spriteSheetURL(monsterID: String, root: URL? = nil) -> URL? {
        guard isSafeName(monsterID) else { return nil }
        let folder = (root ?? Self.root()).appendingPathComponent("monsters", isDirectory: true)
        for suffix in scaleSuffixes {
            let url = folder.appendingPathComponent("\(monsterID)-idle\(suffix).json")
            if FileManager.default.fileExists(atPath: url.path) { return url }
        }
        return nil
    }

    static func weaponIconURL(_ weaponID: String, root: URL? = nil) -> URL? {
        iconURL(folder: "weapons", name: weaponID, root: root)
    }

    static func elementIconURL(_ element: DamageType, root: URL? = nil) -> URL? {
        iconURL(folder: "elements", name: element.rawValue, root: root)
    }

    static func materialIconURL(_ materialID: String, root: URL? = nil) -> URL? {
        iconURL(folder: "materials", name: materialID, root: root)
    }

    private static func iconURL(folder: String, name: String, root: URL?) -> URL? {
        guard isSafeName(name) else { return nil }
        let url = (root ?? Self.root()).appendingPathComponent(folder, isDirectory: true)
            .appendingPathComponent("\(name).png")
        return FileManager.default.fileExists(atPath: url.path) ? url : nil
    }

    /// Ids come from a catalog file anyone can edit; one that could walk out of the assets
    /// folder (`../…`) is never turned into a path.
    static func isSafeName(_ name: String) -> Bool {
        guard !name.isEmpty, name.count <= 100, !name.hasPrefix(".") else { return false }
        return name.allSatisfy { $0.isLetter || $0.isNumber || "_-.@".contains($0) }
            && !name.contains("..")
    }
}
