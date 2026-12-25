import AppKit

/// Icons of the apps that agents run in. Used by the app and by the widget, which draws them itself.
@MainActor
enum AppIcon {
    private static var cache: [String: NSImage] = [:]

    static func image(_ path: String) -> NSImage? {
        if let image = cache[path] { return image }
        guard FileManager.default.fileExists(atPath: path) else { return nil }
        // Redrawn small: a widget may only hold little images, and a full icon carries sizes up to 1024.
        let icon = NSWorkspace.shared.icon(forFile: path), side = 96
        guard let bitmap = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side, bitsPerSample: 8,
                                            samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                            colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { return nil }
        NSGraphicsContext.saveGraphicsState()
        NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: bitmap)
        icon.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
        NSGraphicsContext.restoreGraphicsState()
        let image = NSImage(size: NSSize(width: side, height: side))
        image.addRepresentation(bitmap)
        cache[path] = image
        return image
    }
}
