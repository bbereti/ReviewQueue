import ImageIO
import SwiftUI

/// Clawd pixel-art sprites from App/Sprites, drawn with hard pixel edges at any size.
/// SwiftUI's Image doesn't play GIFs, so frames are decoded once and stepped through here.
struct Sprite: View {
    enum Name: String {
        case clawd, working = "clawd-working", lgtm = "clawd-lgtm", ok = "clawd-ok", ng = "clawd-ng"
        case stopped = "clawd-stopped"
    }

    enum Playback { case loop, once }

    let name: Name
    var size: CGFloat = 18
    var playback: Playback = .loop
    /// Changing it plays a `.once` sprite again, e.g. when the row is hovered.
    var replay = false

    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    @State private var start = Date.now
    @State private var finished = false

    var body: some View {
        let frames = SpriteFrames.load(name)
        Group {
            if frames.images.count <= 1 || reduceMotion {
                // Still: a looping sprite's first frame, a one-shot's end pose.
                pixels(playback == .loop ? frames.images.first : frames.images.last)
            } else {
                TimelineView(.animation(paused: finished)) { context in
                    pixels(frames.image(at: context.date.timeIntervalSince(start), loop: playback == .loop))
                }
            }
        }
        .frame(width: size, height: size)
        .onChange(of: replay) {
            start = .now
            finished = false
        }
        // A one-shot stops redrawing once it has played.
        .task(id: start) {
            guard playback == .once else { return }
            try? await Task.sleep(for: .seconds(frames.duration))
            finished = true
        }
    }

    @ViewBuilder private func pixels(_ image: CGImage?) -> some View {
        if let image {
            Image(decorative: image, scale: 1)
                .resizable()
                .interpolation(.none)
                .aspectRatio(contentMode: .fit)
        }
    }
}

@MainActor
private enum SpriteFrames {
    struct Frames {
        let images: [CGImage]
        let delays: [Double]
        var duration: Double { delays.reduce(0, +) }

        /// The frame showing `elapsed` seconds in; a one-shot holds its last frame.
        func image(at elapsed: Double, loop: Bool) -> CGImage? {
            guard duration > 0 else { return images.first }
            var t = loop ? elapsed.truncatingRemainder(dividingBy: duration) : elapsed
            for (image, delay) in zip(images, delays) {
                if t < delay { return image }
                t -= delay
            }
            return images.last
        }
    }

    private static var cache: [Sprite.Name: Frames] = [:]

    static func load(_ name: Sprite.Name) -> Frames {
        if let cached = cache[name] { return cached }
        let url = Bundle.main.url(forResource: name.rawValue, withExtension: "gif")
            ?? Bundle.main.url(forResource: name.rawValue, withExtension: "png")
        var images: [CGImage] = []
        var delays: [Double] = []
        if let url, let source = CGImageSourceCreateWithURL(url as CFURL, nil) {
            for index in 0..<CGImageSourceGetCount(source) {
                guard let image = CGImageSourceCreateImageAtIndex(source, index, nil) else { continue }
                let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil) as? [CFString: Any]
                let gif = properties?[kCGImagePropertyGIFDictionary] as? [CFString: Any]
                images.append(image)
                delays.append((gif?[kCGImagePropertyGIFUnclampedDelayTime] as? Double).map { max($0, 0.02) } ?? 0.1)
            }
        }
        let frames = Frames(images: images, delays: delays)
        cache[name] = frames
        return frames
    }
}
