import AppKit
@testable import SanductorInterface
import SwiftUI
import Testing

@MainActor
struct StatusIconStyleTests {
    // MARK: Internal

    @Test(arguments: [ColorScheme.light, .dark], [false, true])
    func `blue status glyphs meet non-text contrast on neutral and selected rows`(
        scheme: ColorScheme, selected: Bool,
    ) throws {
        let background: Color = selected ? Color(nsColor: .systemIndigo) : (scheme == .dark ? .black : .white)
        let renderer = ImageRenderer(content: HStack(spacing: 0) {
            Rectangle().fill(StatusIconStyle(colour: .blue))
            Rectangle().fill(background)
            Rectangle().fill(Color.blue)
        }
        .frame(width: 3, height: 1)
        .tint(.white)
        .environment(\.backgroundProminence, selected ? .increased : .standard)
        .environment(\.colorScheme, scheme))
        let image = try #require(renderer.cgImage)
        let space = try #require(CGColorSpace(name: CGColorSpace.linearSRGB))
        var pixels = [UInt8](repeating: 0, count: 12)
        try pixels.withUnsafeMutableBytes { buffer in
            let context = try #require(unsafe CGContext(
                data: buffer.baseAddress,
                width: 3,
                height: 1,
                bitsPerComponent: 8,
                bytesPerRow: 12,
                space: space,
                bitmapInfo: CGImageAlphaInfo.premultipliedLast.rawValue,
            ))
            context.draw(image, in: CGRect(x: 0, y: 0, width: 3, height: 1))
        }
        let glyph = Self.luminance(pixels[0 ..< 3])
        let surface = Self.luminance(pixels[4 ..< 7])
        #expect((max(glyph, surface) + 0.05) / (min(glyph, surface) + 0.05) >= 3)
        if selected == false, scheme == .dark {
            #expect(glyph > Self.luminance(pixels[8 ..< 11]))
        }
    }

    // MARK: Private

    private static func luminance(_ rgb: ArraySlice<UInt8>) -> Double {
        let weights = [0.2126, 0.7152, 0.0722]
        return zip(rgb, weights).reduce(0) { $0 + Double($1.0) * $1.1 } / 255
    }
}
