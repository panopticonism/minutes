import AppKit

/// The menu bar's recording icon: a dot and five bars that move with the sound being recorded.
/// With nothing to hear the bars shrink to a flat row of dots.
enum SoundIcon {
    static let steps = 6

    static func image(step: Int) -> NSImage {
        images[max(0, min(steps, step))]
    }

    private static let images: [NSImage] = (0...steps).map(draw)

    private static func draw(_ step: Int) -> NSImage {
        let image = NSImage(size: NSSize(width: 31, height: 16), flipped: false) { _ in
            NSColor.black.setFill()
            NSBezierPath(ovalIn: NSRect(x: 0, y: 4, width: 8, height: 8)).fill()
            let shape: [CGFloat] = [0.5, 0.85, 1, 0.7, 0.45]
            for (i, part) in shape.enumerated() {
                let height = 2 + 12 * part * CGFloat(step) / CGFloat(steps)
                NSBezierPath(roundedRect: NSRect(x: 12 + CGFloat(i) * 4, y: 8 - height / 2, width: 2, height: height),
                             xRadius: 1, yRadius: 1).fill()
            }
            return true
        }
        image.isTemplate = true // black or white, whichever the menu bar needs
        return image
    }
}
